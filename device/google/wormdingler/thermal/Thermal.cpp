// SPDX-License-Identifier: Apache-2.0

#include <aidl/android/hardware/thermal/BnThermal.h>
#include <android-base/file.h>
#include <android-base/logging.h>
#include <android-base/parseint.h>
#include <android-base/strings.h>
#include <android/binder_manager.h>
#include <android/binder_process.h>

#include <algorithm>
#include <array>
#include <chrono>
#include <cmath>
#include <filesystem>
#include <mutex>
#include <optional>
#include <string>
#include <thread>
#include <tuple>
#include <vector>

namespace {

using namespace aidl::android::hardware::thermal;
using ndk::ScopedAStatus;

constexpr auto kThermalRoot = "/sys/devices/virtual/thermal";
constexpr size_t kSeverityCount = static_cast<size_t>(ThrottlingSeverity::SHUTDOWN) + 1;
using Thresholds = std::array<float, kSeverityCount>;

std::string ReadText(const std::filesystem::path& path) {
    std::string contents;
    if (!android::base::ReadFileToString(path, &contents)) return {};
    return android::base::Trim(contents);
}

std::optional<int64_t> ReadInt(const std::filesystem::path& path) {
    int64_t value;
    if (!android::base::ParseInt(ReadText(path), &value)) return std::nullopt;
    return value;
}

TemperatureType SensorType(const std::string& name) {
    if (name.starts_with("cpu")) return TemperatureType::CPU;
    if (name.starts_with("gpuss")) return TemperatureType::GPU;
    if (name.starts_with("sbs-")) return TemperatureType::BATTERY;
    if (name == "skin-temp-thermal") return TemperatureType::SKIN;
    return TemperatureType::UNKNOWN;
}

CoolingType DeviceType(const std::string& name) {
    if (name.starts_with("cpufreq")) return CoolingType::CPU;
    if (name.starts_with("devfreq") || name.starts_with("gpu")) return CoolingType::GPU;
    return CoolingType::COMPONENT;
}

struct Sensor {
    std::filesystem::path path;
    std::string name;
    TemperatureType type;
    Thresholds hot;
    Thresholds hysteresis;
    ThrottlingSeverity severity = ThrottlingSeverity::NONE;

    void readTrips() {
        hot.fill(NAN);
        hysteresis.fill(0);
        std::vector<std::pair<float, float>> passiveTrips;
        for (size_t i = 0;; ++i) {
            const auto prefix = "trip_point_" + std::to_string(i);
            const auto tripType = ReadText(path / (prefix + "_type"));
            if (tripType.empty()) break;
            const auto tripTemp = ReadInt(path / (prefix + "_temp"));
            if (!tripTemp) continue;
            const float temperature = *tripTemp / 1000.0f;
            const float margin = ReadInt(path / (prefix + "_hyst")).value_or(0) / 1000.0f;
            if (tripType == "passive") {
                passiveTrips.emplace_back(temperature, margin);
            } else if (tripType == "hot" || tripType == "critical") {
                const auto level = tripType == "critical" ? ThrottlingSeverity::SHUTDOWN
                                                          : ThrottlingSeverity::CRITICAL;
                hot[static_cast<size_t>(level)] = temperature;
                hysteresis[static_cast<size_t>(level)] = margin;
            }
        }
        std::sort(passiveTrips.begin(), passiveTrips.end());
        if (passiveTrips.size() > 2) {
            const auto lightLevel = static_cast<size_t>(ThrottlingSeverity::LIGHT);
            std::tie(hot[lightLevel], hysteresis[lightLevel]) = passiveTrips[0];
            const auto moderateLevel = static_cast<size_t>(ThrottlingSeverity::MODERATE);
            std::tie(hot[moderateLevel], hysteresis[moderateLevel]) = passiveTrips[1];
            const auto severeLevel = static_cast<size_t>(ThrottlingSeverity::SEVERE);
            std::tie(hot[severeLevel], hysteresis[severeLevel]) = passiveTrips.back();
        } else {
            if (!passiveTrips.empty()) {
                const auto level = static_cast<size_t>(ThrottlingSeverity::MODERATE);
                std::tie(hot[level], hysteresis[level]) = passiveTrips.front();
            }
            if (passiveTrips.size() > 1) {
                const auto level = static_cast<size_t>(ThrottlingSeverity::SEVERE);
                std::tie(hot[level], hysteresis[level]) = passiveTrips.back();
            }
        }
    }

    Temperature read() {
        const auto sample = ReadInt(path / "temp");
        if (!sample) return {type, name, NAN, severity};
        const float value = *sample / 1000.0f;
        auto next = ThrottlingSeverity::NONE;
        for (size_t level = 1; level < hot.size(); ++level) {
            const float threshold = hot[level] -
                    (static_cast<size_t>(severity) >= level ? hysteresis[level] : 0);
            if (value >= threshold) next = static_cast<ThrottlingSeverity>(level);
        }
        severity = next;
        return {type, name, value, severity};
    }
};

template <typename Callback, typename Type>
class Callbacks {
  public:
    ScopedAStatus add(const std::shared_ptr<Callback>& callback, std::optional<Type> type) {
        if (!callback) return Invalid("Missing callback");
        std::lock_guard lock(mutex);
        std::erase_if(entries, [](const auto& entry) {
            return !AIBinder_isAlive(entry.callback->asBinder().get());
        });
        if (find(callback) != entries.end()) return Invalid("Callback already registered");
        entries.push_back({callback, type});
        return ScopedAStatus::ok();
    }

    ScopedAStatus remove(const std::shared_ptr<Callback>& callback) {
        if (!callback) return Invalid("Missing callback");
        std::lock_guard lock(mutex);
        const auto entry = find(callback);
        if (entry == entries.end()) return Invalid("Callback has not been registered");
        entries.erase(entry);
        return ScopedAStatus::ok();
    }

    template <typename Sample, typename Notify>
    void send(const Sample& sample, Notify notify) {
        std::vector<std::shared_ptr<Callback>> callbacks;
        {
            std::lock_guard lock(mutex);
            for (const auto& entry : entries) {
                if (!entry.type || entry.type == sample.type) callbacks.push_back(entry.callback);
            }
        }
        for (const auto& callback : callbacks) {
            const auto status = ((*callback).*notify)(sample);
            if (status.getStatus() == STATUS_DEAD_OBJECT) remove(callback);
        }
    }

  private:
    struct Entry {
        std::shared_ptr<Callback> callback;
        std::optional<Type> type;
    };

    auto find(const std::shared_ptr<Callback>& callback) {
        const auto binder = callback->asBinder();
        return std::find_if(entries.begin(), entries.end(), [&](const Entry& entry) {
            return entry.callback->asBinder().get() == binder.get();
        });
    }

    static ScopedAStatus Invalid(const char* message) {
        return ScopedAStatus::fromExceptionCodeWithMessage(EX_ILLEGAL_ARGUMENT, message);
    }

    std::mutex mutex;
    std::vector<Entry> entries;
};

class Thermal final : public BnThermal {
  public:
    Thermal() { discover(); }

    void discover() {
        std::lock_guard lock(sensorMutex);
        if (!sensors.empty() || !devices.empty()) return;
        std::vector<std::filesystem::path> paths;
        std::error_code error;
        for (std::filesystem::directory_iterator it(kThermalRoot, error), end;
             !error && it != end; it.increment(error)) {
            paths.push_back(it->path());
        }
        std::sort(paths.begin(), paths.end());
        for (const auto& path : paths) {
            const auto id = path.filename().string();
            if (!id.starts_with("thermal_zone") && !id.starts_with("cooling_device")) continue;
            const auto name = ReadText(path / "type");
            if (name.empty()) continue;
            if (id.starts_with("thermal_zone")) {
                Sensor sensor{path, name, SensorType(name), {}, {}};
                sensor.readTrips();
                sensors.push_back(std::move(sensor));
            } else {
                devices.emplace_back(path, CoolingDevice{DeviceType(name), name + "-" + id,
                                                          -1, -1, -1, -1});
            }
        }
        if (sensors.empty()) {
            LOG(WARNING) << "No kernel thermal zones discovered yet; will retry";
        }
    }

    ScopedAStatus getTemperatures(std::vector<Temperature>* out) override {
        return readTemperatures(std::nullopt, out);
    }
    ScopedAStatus getTemperaturesWithType(TemperatureType type,
                                           std::vector<Temperature>* out) override {
        return readTemperatures(type, out);
    }
    ScopedAStatus getTemperatureThresholds(std::vector<TemperatureThreshold>* out) override {
        return readThresholds(std::nullopt, out);
    }
    ScopedAStatus getTemperatureThresholdsWithType(
            TemperatureType type, std::vector<TemperatureThreshold>* out) override {
        return readThresholds(type, out);
    }
    ScopedAStatus getCoolingDevices(std::vector<CoolingDevice>* out) override {
        return readCooling(std::nullopt, out);
    }
    ScopedAStatus getCoolingDevicesWithType(CoolingType type,
                                             std::vector<CoolingDevice>* out) override {
        return readCooling(type, out);
    }
    ScopedAStatus registerThermalChangedCallback(
            const std::shared_ptr<IThermalChangedCallback>& callback) override {
        return thermalCallbacks.add(callback, std::nullopt);
    }
    ScopedAStatus registerThermalChangedCallbackWithType(
            const std::shared_ptr<IThermalChangedCallback>& callback, TemperatureType type) override {
        return thermalCallbacks.add(callback, type);
    }
    ScopedAStatus unregisterThermalChangedCallback(
            const std::shared_ptr<IThermalChangedCallback>& callback) override {
        return thermalCallbacks.remove(callback);
    }
    ScopedAStatus registerCoolingDeviceChangedCallbackWithType(
            const std::shared_ptr<ICoolingDeviceChangedCallback>& callback, CoolingType type) override {
        return coolingCallbacks.add(callback, type);
    }
    ScopedAStatus unregisterCoolingDeviceChangedCallback(
            const std::shared_ptr<ICoolingDeviceChangedCallback>& callback) override {
        return coolingCallbacks.remove(callback);
    }
    ScopedAStatus forecastSkinTemperature(int32_t seconds, float*) override {
        if (seconds < 0) {
            return ScopedAStatus::fromExceptionCodeWithMessage(EX_ILLEGAL_ARGUMENT,
                                                               "Negative forecast interval");
        }
        return ScopedAStatus::fromExceptionCodeWithMessage(EX_UNSUPPORTED_OPERATION,
                                                           "No calibrated temperature forecast");
    }

    [[noreturn]] void watch() {
        std::vector<Temperature> previousTemperatures;
        std::vector<CoolingDevice> previousCooling;
        for (;;) {
            discover();
            std::vector<Temperature> temperatures;
            std::vector<CoolingDevice> cooling;
            getTemperatures(&temperatures);
            getCoolingDevices(&cooling);
            for (size_t i = 0; i < std::min(previousTemperatures.size(), temperatures.size()); ++i) {
                if (temperatures[i].throttlingStatus != previousTemperatures[i].throttlingStatus) {
                    thermalCallbacks.send(temperatures[i], &IThermalChangedCallback::notifyThrottling);
                }
            }
            for (size_t i = 0; i < std::min(previousCooling.size(), cooling.size()); ++i) {
                if (cooling[i].value != previousCooling[i].value) {
                    coolingCallbacks.send(cooling[i],
                                          &ICoolingDeviceChangedCallback::notifyCoolingDeviceChanged);
                }
            }
            previousTemperatures = std::move(temperatures);
            previousCooling = std::move(cooling);
            // Ordinary monotonic sleep does not wake the device from suspend.
            std::this_thread::sleep_for(std::chrono::seconds(5));
        }
    }

  private:
    ScopedAStatus readTemperatures(std::optional<TemperatureType> type,
                                  std::vector<Temperature>* out) {
        std::lock_guard lock(sensorMutex);
        for (auto& sensor : sensors) {
            if (!type || sensor.type == type) out->push_back(sensor.read());
        }
        return ScopedAStatus::ok();
    }

    ScopedAStatus readThresholds(std::optional<TemperatureType> type,
                                std::vector<TemperatureThreshold>* out) {
        std::lock_guard lock(sensorMutex);
        for (const auto& sensor : sensors) {
            if (!type || sensor.type == type) {
                out->push_back({sensor.type, sensor.name,
                                {sensor.hot.begin(), sensor.hot.end()},
                                std::vector<float>(kSeverityCount, NAN)});
            }
        }
        return ScopedAStatus::ok();
    }

    ScopedAStatus readCooling(std::optional<CoolingType> type, std::vector<CoolingDevice>* out) {
        std::lock_guard lock(sensorMutex);
        for (const auto& [path, device] : devices) {
            if (!type || device.type == type) {
                out->push_back(device);
                out->back().value = ReadInt(path / "cur_state").value_or(-1);
            }
        }
        return ScopedAStatus::ok();
    }

    std::mutex sensorMutex;
    std::vector<Sensor> sensors;
    std::vector<std::pair<std::filesystem::path, CoolingDevice>> devices;
    Callbacks<IThermalChangedCallback, TemperatureType> thermalCallbacks;
    Callbacks<ICoolingDeviceChangedCallback, CoolingType> coolingCallbacks;
};

}  // namespace

int main() {
    ABinderProcess_setThreadPoolMaxThreadCount(2);
    auto thermal = ndk::SharedRefBase::make<Thermal>();
    const auto instance = std::string(Thermal::descriptor) + "/default";
    CHECK(AServiceManager_addService(thermal->asBinder().get(), instance.c_str()) == STATUS_OK);
    ABinderProcess_startThreadPool();
    thermal->watch();
}

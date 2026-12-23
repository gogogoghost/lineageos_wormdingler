// SPDX-License-Identifier: Apache-2.0
#include <chrono>
#include <cstdlib>
#include <cstring>
#include <memory>
#include <thread>

#include <android-base/logging.h>
#include <tinyalsa/asoundlib.h>

namespace {

std::unique_ptr<mixer, decltype(&mixer_close)> OpenInternalMixer() {
    constexpr int kMaxCards = 8;
    constexpr int kMaxAttempts = 10;
    for (int attempt = 0; attempt < kMaxAttempts; ++attempt) {
        for (int card = 0; card < kMaxCards; ++card) {
            std::unique_ptr<mixer, decltype(&mixer_close)> candidate(mixer_open(card), mixer_close);
            if (!candidate) continue;
            const char* name = mixer_get_name(candidate.get());
            if (name && (std::strstr(name, "sc7180") || std::strstr(name, "rt5682") ||
                         std::strstr(name, "Google"))) {
                return candidate;
            }
            if (mixer_get_ctl_by_name(candidate.get(), "IF1 01 ADC Swap Mux")) {
                return candidate;
            }
        }
        std::this_thread::sleep_for(std::chrono::milliseconds(100));
    }
    return {nullptr, mixer_close};
}

}  // namespace

int main() {
    auto card = OpenInternalMixer();
    if (!card) {
        LOG(ERROR) << "Unable to open the internal sound card";
        return EXIT_FAILURE;
    }

    // Internal DMIC route from the SC7180 RT5682 single-microphone UCM profile.
    const struct {
        const char* name;
        const char* value;
    } selectors[] = {
        {"IF1 01 ADC Swap Mux", "R/L"},
        {"Stereo1 ADC L2 Mux", "DMIC"},
        {"Stereo1 ADC R2 Mux", "DMIC"},
    };
    for (const auto& selector : selectors) {
        auto* control = mixer_get_ctl_by_name(card.get(), selector.name);
        if (!control || mixer_ctl_set_enum_by_string(control, selector.value) != 0) {
            LOG(ERROR) << "Unable to configure " << selector.name;
            return EXIT_FAILURE;
        }
    }

    const struct {
        const char* name;
        int value;
    } controls[] = {
        {"Stereo1 ADC MIXL ADC1 Switch", 0},
        {"Stereo1 ADC MIXR ADC1 Switch", 0},
        {"Stereo1 ADC MIXL ADC2 Switch", 1},
        {"Stereo1 ADC MIXR ADC2 Switch", 1},
        {"STO1 ADC Capture Volume", 50},
        {"STO1 ADC Boost Gain Volume", 1},
        {"STO1 ADC Capture Switch", 1},
    };
    for (const auto& setting : controls) {
        auto* control = mixer_get_ctl_by_name(card.get(), setting.name);
        if (!control) {
            LOG(ERROR) << "Mixer control missing: " << setting.name;
            return EXIT_FAILURE;
        }
        for (unsigned int i = 0; i < mixer_ctl_get_num_values(control); ++i) {
            if (mixer_ctl_set_value(control, i, setting.value) != 0) {
                LOG(ERROR) << "Unable to configure " << setting.name;
                return EXIT_FAILURE;
            }
        }
    }
    return EXIT_SUCCESS;
}

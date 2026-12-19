// SPDX-License-Identifier: Apache-2.0
#define LOG_TAG "wormdingler-camera-labels"

#include <glob.h>
#include <log/log.h>
#include <selinux/selinux.h>
#include <string.h>
#include <sys/stat.h>

int main(void) {
    static const char fallback_label[] = "u:object_r:device:s0";
    static const char camera_label[] = "u:object_r:video_device:s0";
    glob_t devices = {0};
    int result = glob("/dev/v4l-subdev[0-9]*", GLOB_NOSORT, NULL, &devices);
    if (result != 0) {
        ALOGE("Cannot find camera subdevices (glob error %d)", result);
        globfree(&devices);
        return 1;
    }

    int failed = 0;
    for (size_t i = 0; i < devices.gl_pathc; ++i) {
        const char *path = devices.gl_pathv[i];
        struct stat stat_info;
        if (lstat(path, &stat_info) != 0 || !S_ISCHR(stat_info.st_mode)) continue;

        char *label = NULL;
        if (lgetfilecon(path, &label) < 0) {
            ALOGE("Cannot read the camera label on %s", path);
            failed = 1;
            continue;
        }
        if (strcmp(label, fallback_label) == 0) {
            if (lsetfilecon(path, camera_label) == 0) {
                ALOGI("Restored the camera label on %s", path);
            } else {
                ALOGE("Cannot restore the camera label on %s", path);
                failed = 1;
            }
        }
        freecon(label);
    }
    globfree(&devices);
    return failed;
}

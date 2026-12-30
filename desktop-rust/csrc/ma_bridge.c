#include <stdint.h>
#include <stdlib.h>
#include <string.h>

#define MA_NO_DECODING
#define MA_NO_ENCODING
#define MA_NO_RESOURCE_MANAGER
#define MA_NO_NODE_GRAPH
#define MA_NO_GENERATION
#define MA_NO_ENGINE
#define MA_NO_JACK
#define MINIAUDIO_IMPLEMENTATION
#include "miniaudio.h"

typedef void (*convx_audio_cb)(float* output, uint32_t frame_count, uint32_t channels, void* userdata);

typedef struct {
    ma_device device;
    convx_audio_cb callback;
    void* userdata;
    uint32_t channels;
} ConvxAudioDevice;

static void convx_data_callback(ma_device* pDevice, void* pOutput, const void* pInput, ma_uint32 frameCount) {
    (void)pInput;
    ConvxAudioDevice* dev = (ConvxAudioDevice*)pDevice->pUserData;
    if (dev && dev->callback && pOutput) {
        dev->callback((float*)pOutput, (uint32_t)frameCount, dev->channels, dev->userdata);
    } else if (pOutput) {
        memset(pOutput, 0, frameCount * 2 * sizeof(float));
    }
}

void* convx_audio_init(uint32_t sample_rate, uint32_t channels, convx_audio_cb cb, void* userdata) {
    ConvxAudioDevice* dev = (ConvxAudioDevice*)calloc(1, sizeof(ConvxAudioDevice));
    if (!dev) return NULL;
    dev->callback = cb;
    dev->userdata = userdata;
    dev->channels = channels;

    ma_device_config config = ma_device_config_init(ma_device_type_playback);
    config.playback.format   = ma_format_f32;
    config.playback.channels = channels;
    config.sampleRate        = sample_rate;
    config.dataCallback      = convx_data_callback;
    config.pUserData         = dev;
    config.periodSizeInMilliseconds = 20;

    if (ma_device_init(NULL, &config, &dev->device) != MA_SUCCESS) {
        free(dev);
        return NULL;
    }
    return dev;
}

int convx_audio_start(void* handle) {
    if (!handle) return -1;
    ConvxAudioDevice* dev = (ConvxAudioDevice*)handle;
    return ma_device_start(&dev->device) == MA_SUCCESS ? 0 : -1;
}

int convx_audio_stop(void* handle) {
    if (!handle) return -1;
    ConvxAudioDevice* dev = (ConvxAudioDevice*)handle;
    return ma_device_stop(&dev->device) == MA_SUCCESS ? 0 : -1;
}

void convx_audio_destroy(void* handle) {
    if (!handle) return;
    ConvxAudioDevice* dev = (ConvxAudioDevice*)handle;
    ma_device_uninit(&dev->device);
    free(dev);
}

// Shared implementation. Include in exactly one translation unit per host.
#pragma once
#include "GameCore.h"
#include "GameRead.h"
#include <string.h>
#include <mgba/core/core.h>
#include <mgba/core/cheats.h>
#include <mgba/core/log.h>
static struct mCore *core;
#include <mgba/core/blip_buf.h>
#include <stdatomic.h>
#include "GameReadImpl.h"

// Single producer on the emulation thread, single consumer in AVAudioEngine.
// Indices wrap as unsigned counters. Reset only with the engine stopped.
enum { Capacity = 8192, QueueLimit = 6144, PrimeFrames = 2400 };
static int16_t pcm[2][Capacity];
static atomic_uint produced, consumed;
static bool primed;
void gameClearAudio(void){
    produced=consumed=0;
    primed=false;
}
void gameAudio(float *left,float *right,uint32_t frames){
    unsigned read=atomic_load_explicit(&consumed,memory_order_relaxed);
    unsigned available=atomic_load_explicit(&produced,memory_order_acquire)-read;
    bool fadeIn = !primed;
    if (!primed && available >= PrimeFrames && available >= frames) primed=true;
    unsigned count=primed?(frames<available?frames:available):0;
    for(unsigned i=0;i<count;i++){
        unsigned slot=(read+i)%Capacity;
        float gain=1.f;
        // Avoid clicks when audio restarts after a stalled display refresh.
        if (fadeIn && i<64) gain=(float)i/64.f;
        if (count<frames && count-i<64) gain*=((float)(count-i-1))/64.f;
        left[i]=pcm[0][slot]/32768.f*gain;
        right[i]=pcm[1][slot]/32768.f*gain;
    }
    if(count<frames){
        primed=false;
        memset(left+count,0,(frames-count)*sizeof(float));
        memset(right+count,0,(frames-count)*sizeof(float));
    }
    atomic_store_explicit(&consumed,read+count,memory_order_release);
}
// Drain every sample from this cartridge frame, before accepting the next
// input.
static void collectAudio(void) {
  unsigned write = atomic_load_explicit(&produced, memory_order_relaxed);
  unsigned used = write - atomic_load_explicit(&consumed, memory_order_acquire);
  blip_t *l = core->getAudioChannel(core, 0),
         *r = core->getAudioChannel(core, 1);
  int16_t temp[2][4096];
  while (blip_samples_avail(l) > 0 && blip_samples_avail(r) > 0) {
    int count = blip_samples_avail(l);
    if (count > blip_samples_avail(r))
      count = blip_samples_avail(r);
    if (count > 4096)
      count = 4096;
    blip_read_samples(l, temp[0], count, 0);
    blip_read_samples(r, temp[1], count, 0);
    // Keep latency bounded if the audio device is interrupted.
    if (used + count > QueueLimit)
      continue;
    for (int i = 0; i < count; i++, write++) {
      pcm[0][write % Capacity] = temp[0][i];
      pcm[1][write % Capacity] = temp[1][i];
    }
    used += count;
  }
  atomic_store_explicit(&produced, write, memory_order_release);
}
static color_t video[256*224];
static unsigned width,height;
int gameWidth(void){return width;}
int gameHeight(void){return height;}
double gameRate(void){return (double)core->frequency(core)/core->frameCycles(core);}
// Owned by the current cartridge. All cheat operations run on the display thread.
static struct mCheatSet *personalCheats;
static void removePersonalCheats(struct mCheatDevice *device) {
    if (!personalCheats) return;
    personalCheats->enabled = false;
    mCheatRefresh(device, personalCheats); // restore ROM patches, if any
    mCheatRemoveSet(device, personalCheats);
    mCheatSetDeinit(personalCheats);
    personalCheats = NULL;
}
bool gameSetCheats(const char *lines, int format) {
    if (!core || !core->cheatDevice || width != 240 || !lines || format < 0 || format > 3)
        return false;
    if (!*lines && !personalCheats) return true;
    struct mCheatDevice *device = core->cheatDevice(core);
    if (!device) return false;
    if (!*lines) {
        removePersonalCheats(device);
        return true;
    }
    // Validate a new group before changing the existing one. Codes are supplied
    // by the player; never patch the cartridge file or enable anything on boot.
    struct mCheatSet *set = device->createSet(device, "Personal cheats");
    if (!set) return false;
    const char *start = lines;
    unsigned count = 0;
    while (*start) {
        const char *end = strchr(start, '\n');
        size_t length = end ? (size_t)(end-start) : strlen(start);
        char line[18];
        if (length >= sizeof(line) || length == 0 || ++count > 64) {
            mCheatSetDeinit(set);
            return false;
        }
        memcpy(line, start, length);
        line[length] = '\0';
        if (!mCheatAddLine(set, line, format)) {
            mCheatSetDeinit(set);
            return false;
        }
        if (!end) break;
        start = end + 1;
    }
    removePersonalCheats(device);
    mCheatAddSet(device, set);
    personalCheats = set;
    return true;
}
void gameClose(void){
    if(!core)return;
    if (personalCheats) removePersonalCheats(core->cheatDevice(core));
    releaseImage();
    mCoreConfigDeinit(&core->config);
    core->deinit(core);
    core=NULL;
}
bool gameRecognizes(const char *path){
    struct mCore *candidate=mCoreFind(path);
    if(!candidate)return false;
    free(candidate);
    return true;
}
_Static_assert(sizeof(color_t)==4,"expected RGBA8");
static void quiet(struct mLogger*l,int c,enum mLogLevel v,const char*f,va_list args){}
static struct mLogger logger={quiet,0};
int gameBoot(const char *rom,const char *save){
    mLogSetDefaultLogger(&logger);
    gameClose();
    core=mCoreFind(rom);
    if(!core)return 0;
    if(!core->init(core)){free(core);core=NULL;return 0;}
    mCoreInitConfig(core,"field");

    if(!mCoreLoadFile(core,rom)||!mCoreLoadSaveFile(core,save,false)){gameClose();return 0;}
    core->desiredVideoDimensions(core,&width,&height);
    if(!width||!height||width>256||height>224){gameClose();return 0;}
    memset(video,0,sizeof(video));
    core->setVideoBuffer(core,video,width);
    core->reset(core);
    gameClearAudio();
    core->setAudioBufferSize(core,4096);
    for(int i=0;i<2;i++)blip_set_rates(core->getAudioChannel(core,i),core->frequency(core),48000);
    // GB selects its model during reset, which can turn off the SGB border.
    core->desiredVideoDimensions(core,&width,&height);
    core->setVideoBuffer(core,video,width);
    return (int)core->stateSize(core);
}
bool gameRestore(const void *data,size_t length){
    return length==core->stateSize(core)&&core->loadState(core,data);
}
bool gameSave(void *data){return core->saveState(core,data);}
void gameStep(int buttons) {
  core->setKeys(core, buttons & (width == 240 ? 1023 : 255));
  core->runFrame(core);
  collectAudio();
}
const uint32_t *gameVideo(void){return video;}

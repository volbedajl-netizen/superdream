#pragma once
#include <stdint.h>
#include <stddef.h>
#include <stdbool.h>

// One core, one owner on the display thread.
void gameAudio(float *left,float *right,uint32_t frames);
void gameClearAudio(void);
// Apply one GBA cheat group atomically; an empty string disables it.
// Format: 0 auto, 1 CodeBreaker, 2 GameShark, 3 Action Replay.
bool gameSetCheats(const char *lines, int format);
void gameClose(void);
int gameWidth(void);
int gameHeight(void);
double gameRate(void);
bool gameRecognizes(const char *path);
int gameBoot(const char *rom, const char *save);
bool gameRestore(const void *data, size_t length);
bool gameSave(void *data);
#if defined(__APPLE__)
#include <TargetConditionals.h>
#if TARGET_OS_MACCATALYST || defined(STUDIO_CHECKPOINT_TEST)
// Mac reference host only. The core owns the size of its flat state.
size_t macCheckpointSize(void);
#endif
#endif
void gameStep(int buttons);
const uint32_t *gameVideo(void);
// Host clock override for deterministic replays. Does not change save data.
void gameSetClock(bool fixed, int64_t milliseconds);

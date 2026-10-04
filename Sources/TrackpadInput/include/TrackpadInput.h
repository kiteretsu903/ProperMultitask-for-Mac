#ifndef TASKBAR_TRACKPAD_INPUT_H
#define TASKBAR_TRACKPAD_INPUT_H
// MultitouchSupport contact ABI, shared with the MIT-licensed Rectangle reference.
// Keep the native layout in C rather than relying on Swift struct layout.
typedef struct { float x, y; } TaskbarMTPoint;
typedef struct { TaskbarMTPoint position, velocity; } TaskbarMTReadout;
typedef struct {
    int frame; double timestamp;
    int identifier, state, fingerID, handID;
    TaskbarMTReadout normalized;
    float size; int pressure; float angle, majorAxis, minorAxis;
    TaskbarMTReadout absolute;
    int unknown1, unknown2; float zDensity;
} TaskbarMTTouch;
typedef int (*TaskbarMTCallback)(void *, TaskbarMTTouch *, int, double, int);
#endif

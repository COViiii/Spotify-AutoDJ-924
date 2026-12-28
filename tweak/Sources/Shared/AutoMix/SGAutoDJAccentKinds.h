#pragma once
typedef enum {
    SGDJDry, SGDJDrop, SGDJEcho, SGDJRoll, SGDJReverb, SGDJTape, SGDJFake,
    SGDJHighPass, SGDJLowPass, SGDJGate, SGDJSpin, SGDJDub, SGDJFlange,
    SGDJReverse, SGDJPanning, SGDJAccentCount,
    // SGDJAccentCount is the existing prepared-stems renderer sentinel.
    SGDJBassExchange, SGDJPhraseLift, SGDJLayer, SGDJTwinDrop, SGDJHookAnswer,
    SGDJBridge, SGDJLayerLong, SGDJRenderModeCount
} SGDJAccent;

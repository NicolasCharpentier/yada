// Smoothness measurement (native/smoothness.m), as seen by the canvas.
#pragma once
#import <Metal/Metal.h>
extern int gSmoothness;
void yt_smoothness_text(double seconds, double masks_share, int masks);
void yt_smoothness_rendered(id<MTLCommandBuffer> cb, int end);

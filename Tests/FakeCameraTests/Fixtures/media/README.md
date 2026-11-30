# Media fixtures

Tiny synthetic clips for the fake camera, made with the stock ffmpeg test pattern (no camera footage):

    ffmpeg -f lavfi -i testsrc2=size=640x360:rate=10 -t 3 -c:v libx264 -profile:v main -pix_fmt yuv420p -g 10 -bf 0 -b:v 60k \
           -x264-params repeat-headers=1:aud=0:sliced-threads=0:slices=1 -f h264 h264_main.h264
    ffmpeg -f lavfi -i testsrc2=size=640x360:rate=10 -t 3 -c:v libx265 -pix_fmt yuv420p -b:v 60k \
           -x265-params keyint=10:min-keyint=10:bframes=0:repeat-headers=1:info=0 -f hevc h265_main.h265
    (the *_sub files are the same at size=320x180)
    ffmpeg -f lavfi -i sine=frequency=440:sample_rate=16000 -t 3 -ac 1 -c:a aac -b:a 24k -f adts aac_16k_mono.aac

Ten frames a second, a keyframe every second, one slice per frame, parameter sets repeated at each keyframe.
G.711 sound is generated in code (FakeMedia.swift).

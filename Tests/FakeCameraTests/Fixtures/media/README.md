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

`h264_person.h264` is for the built-in detector (the test that needs CAMDWELL_ORT_LIB and CAMDWELL_DETECT_MODEL): a
plain grey view for 720 frames, then part of `../detect/person-and-car.jpg` ("Man Milwaukee art museum (Unsplash)"
by Luke Porter, CC0, from Wikimedia Commons) steps across it, one step at each keyframe, a keyframe every 40 frames:

    ffmpeg -f lavfi -i color=c=0x707070:s=640x360:r=10 -i ../detect/person-and-car.jpg -filter_complex \
           "[1:v]crop=iw*0.48:ih:iw*0.08:0,scale=144:200[p];[0:v][p]overlay=x='40+30*floor((n-720)/40)':y=120:enable='gte(n,720)'" \
           -frames:v 1120 -c:v libx264 -profile:v main -pix_fmt yuv420p -g 40 -keyint_min 40 -sc_threshold 0 -bf 0 -crf 30 \
           -x264-params repeat-headers=1:aud=0:sliced-threads=0:slices=1 -f h264 h264_person.h264

# Where the engine comes from

`Sources/MediaProject`, `Sources/MediaEngine` and `Sources/MediaAudioAnalysis` come from **BashCut**, a video editor for the Mac written in Swift, MIT licence (`LICENSE-BashCut`, copyright Nolan): https://github.com/dongnguyenvie/BashCut, commit `7128e31`.

Taken: the film and its undoable operations, the renderer and the exporter, the measures of the sound. Not taken: its windows, its agent, its command line, its plugins, ffmpeg, the voice cloning, the samples of transitions.

Changed:

1. The modules have other names (`MediaProject` was `BashCutProject`).
2. `ProjectHistory` keeps its states in arrays: no outside package is needed.
3. `Handoff` gives an object of AVFoundation to the queue that uses it, and two deprecated readings go through `load`.
4. `MediaReverser` asks whether the video can be decoded before it opens an encoder: in the locked space of a plugin, the other order leaves the program with neither.

Everything in `Sources/Editor` is Nemeka's.

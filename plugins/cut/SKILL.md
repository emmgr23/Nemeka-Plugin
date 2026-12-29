---
name: cut
description: How to edit a film with Cut.
---

The film is a list of pieces, one after the other. Each piece shows a part of a video. Times are seconds in the film, from its beginning, except in `trim`, which counts in the video itself.

- Call `film` first: it gives the pieces with their numbers. The numbers move after each change, so use the ones in the last answer.
- To take a passage out, `cut_out` with its two times. To take the silences out, `cut_silences`: it finds them itself.
- To know what the film shows, `look` without a time: twenty pictures of all of it, with their times. Then `look` between two times to find the exact moment something changes. Do not guess, and do not judge a whole piece on one picture: it can hold several scenes. Each picture comes with its average colour: enough to find a cut, a fade or a plain screen when you see no picture.
- After taking a scene out, `look` again before saying it is gone.
- Every change can be taken back with `undo`. No need to ask before a cut.
- A video that is in the folder of the conversation opens with `open_video`: it starts a new film, or goes at the end of this one with `add`. For a video that is elsewhere, the person uses the button on the page, or puts it in the conversation.
- `export` only when the person asks for the file. It lands in the folder of the conversation, with the name they gave.

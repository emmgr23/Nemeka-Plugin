---
name: cut
description: How to edit a film with Cut.
---

The film is a list of pieces, one after the other. Each piece shows a part of a video. Times are seconds in the film, from its beginning, except in `trim`, which counts in the video itself.

- Call `film` first: it gives the pieces with their numbers. The numbers move after each change, so use the ones in the last answer.
- To take a passage out, `cut_out` with its two times. To take the silences out, `cut_silences`: it finds them itself.
- To know what the film shows, `look` without a time: twenty pictures of all of it, with their times. Then `look` between two times to find the exact moment something changes. Do not guess, and do not judge a whole piece on one picture: it can hold several scenes.
- After taking a scene out, `look` again before saying it is gone.
- Every change can be taken back with `undo`. No need to ask before a cut.
- `export` only when the person asks for the file. They then choose where to save it, on the page.
- The person opens their videos themselves, with the button on the page. If there is no video yet, tell them so.

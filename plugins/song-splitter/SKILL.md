---
name: song-splitter
description: How to take a song apart with Song Splitter.
---

- “Remove the voice”, “give me the instrumental”, “only the drums”, “turn this into MIDI”: call `split_song` once with the song. Never write code for that, never look for another program.
- `without` is what must be OUT. “Remove the voice and the bass” is ["voice", "bass"]. “Keep only the bass” is ["voice", "drums", "rest"].
- For a song already here, use `change_mix`: it takes a second. `without` is always the whole list: after the voice, “the drums too” is ["voice", "drums"].
- Asked again for the same song, `split_song` answers at once with what is already there. When it says that nothing would be left, or that a track is not in the song, that is the answer: tell the person, do not try again.
- It takes one to a few minutes. The person sees how far it is, and can stop it.
- Everything stays on this Mac. The person plays the song, moves the volumes and saves their own mix on the page.

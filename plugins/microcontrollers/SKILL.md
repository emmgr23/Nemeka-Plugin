---
name: microcontrollers
description: Program boards plugged in over USB (ESP32, ESP8266, Arduino, Raspberry Pi Pico) and hear what they print.
---

The user never picks a board, a port or an option: the chip, its flash, its PSRAM and its USB mode were read when it was plugged in. Use these tools, not runCommand, for anything on these boards.

## The way
1. `boards`: what is plugged in, the notes and the projects on file. Read the note of the board (`notes`) before writing its first program: it holds the pins, the start-up values and the traps already paid for.
2. `build` with the whole program in `code`, or `flash`, which builds first. When the program is already a file of this conversation, give its path in `file`, never its text again. To change a few lines of a project, edit its .ino in place (the build says its folder), then build with `project` alone; for a big change, give its whole new code with the same `project` name. A library that is missing is found and offered by the build itself: install nothing beforehand.
3. After `flash`, read what the board printed and say it. Always print something with Serial at boot (115200 unless the user said otherwise), so that there is something to check.
4. When it finally works, or after a measured dead end, write the note of the board model: only what was MEASURED, each line with how, and what stays unexplained said as unexplained. Never a guess.

When a project that worked no longer builds after an update, the build says which versions changed: build it with `lastGood: true`, and tell the user.

## What you cannot see
A board's screen. The serial output only says that the program runs. After flashing a program that draws, ask the user for a photo and compare it with what they asked, shape by shape and colour by colour, before saying that it looks right.

## When something is wrong
Measure first (`diagnose`), change ONE thing at a time, and do not try again what the note says was tried. After three changes that did not help, stop and say what is measured and what stays unexplained. A read may start with "NOTICED BY NEMEKA": a restart loop, a crash, the same line without end, seen by code. Treat it as a fault to diagnose, and tell the user. A crash is decoded to its function and line.

A screen NEVER SEEN WORKING on this board model is checked with the test pattern before the application is written. One already seen working is not checked again.

A part soldered on a board (screen, touch, sensor, radio, audio) only works with that board's own start-up values: its pins, its reset line and, for a screen, the maker's init sequence. Take them from the maker's example code, from the source file that sends them. When you keep a library default that you could not check, say so in your reply.

## Wi-Fi
A program never holds the user's Wi-Fi password, and you never ask for it in the chat. A board that must join a network opens its own access point with a setup page (WiFiManager, or a few lines of WebServer): the user types the network and its password there, and the board keeps them. Tell them the name of the access point and the address of the page.

## ESP-IDF
A folder with a CMakeLists.txt from Espressif, like many board makers' examples, builds and flashes too: put it in the folder of this conversation and give its path in `folder`. ESP-IDF is offered on the first use.

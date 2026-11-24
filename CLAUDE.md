# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## Formatting rules

- Dates: use `yyyy/mm/dd`, for example `2026/11/23`.
- Numbers: use `,` as the thousands separator and no currency symbols such as `₩` or `$`, for example `1,234,567`, not `1234567` or `₩1,234,567`.

## Repository state

This repository has no source code, build system, linter, or tests, and `main` has no commits yet. It holds two untracked images of a personal name seal (도장). Do not assume a language or toolchain. Update this file when one is added.

## Image assets

- `김성진 도장.jpg` is the original photo of a red seal impression on paper. Its stored size is 4000x3000 with EXIF orientation 6, so it must be rotated 90° clockwise to display upright (3000x4000). Tools that ignore EXIF will load it sideways.
- `김성진 도장_claude.png` is a 1768x1737 RGBA cutout, apparently derived from the JPG. Every visible pixel is the single color RGB(210, 25, 35), and the seal's shape exists only in the alpha channel.

When working with the PNG:

- Inspect or composite it using alpha. Viewers that drop transparency, including Claude Code's image preview, show a solid red square, which does not mean the file is broken.
- Preserve the alpha channel when editing or converting it. Saving to a format without alpha, such as JPEG, destroys the seal.

## Working with the filenames

The filenames contain Korean characters and a space, so always quote them. `git status` shows them as octal escapes by default. Use `git -c core.quotepath=false status` to see them readable.

# VGM Studio public-release checklist (not a release)

## Product gates
- Verify one-tap original and edited playback, iPhone Files selection and cancellation, malformed-file recovery, save and reopen after relaunch, and WAV data on both formats. Run these with synthetic or cleared material.
- Inspect editor and instrument controls in light and dark mode at normal and accessibility text sizes. Check focus order, no colour-only indication, horizontal scrolling, VoiceOver and predictable pitch/selection behavior.
- Inspect performance on a physical iPhone: cold import, first audible playback, seek, pinch zoom on a dense arrangement, edited playback after repeated changes, Bluetooth/headphone disconnect and interrupted exports. The simulator is not evidence for physical device audio timing.
- Use the supplied icon and separately verify distribution rights for it. Do not package anyone's game soundtracks or commercial presets; keep the original After Hours demo and deterministic synthetic test data.

## Shipping and disclosures
- This build uses the pinned libgme commit in the workflow, patched at build time by `Native/install-spc-hook.sh`. GNU LGPL and per-source notices apply; audit the exact linked archive, including Nuked OPN2 and the SNES core. The upstream license text is at https://github.com/libgme/game-music-emu/blob/e5088858f504c200a65b798fa9553dabff089458/license.txt. Before external distribution, confirm notices, an equivalent source package for the modified library, and a compliant way for recipients to relink or otherwise replace it under the chosen distribution terms. This checklist is not a license choice or App Store approval.
- App has no account, analytics or upload in the assessed build. Apple and any chosen Files/share provider manage their own storage independently. Validate the actual Release dependency/link map and app privacy report; keep `PrivacyInfo.xcprivacy` accurate.
- If choosing App Store distribution, make this privacy information available via an approved public policy URL and from the app, complete App Privacy disclosures and use the owner's approved signing and membership. Apple reference: https://developer.apple.com/app-store/review/guidelines/#privacy. Neither submission nor public publication is part of private validation.

## Draft privacy language
VGM Studio does not require an account and does not send your music, projects, instruments, or usage information to the developer. The app reads files you select and processes music on your device. Saved projects and instruments remain in app storage unless you export or share them. Your chosen file provider and device backup settings may keep a copy. Delete saved projects or instruments in the app; exports you’ve saved elsewhere are managed at that destination.

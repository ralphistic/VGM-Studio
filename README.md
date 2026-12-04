# VGM Studio

Native iPhone editor and player. Game Music Emu handles VGM, VGZ and SPC playback. The editor currently works on supported uncompressed Genesis VGM commands and exposes FM, DAC/PCM and PSG lanes. SNES SPC supports original playback, source BRR export, a DSP trace, and semitone transposition of detected notes in a 60-second preview. SNES projects save and reopen pitch edits. SNES move/resize and cross-console instrument assignment are not implemented yet.

On iPhone, use **Open music or project** and open **Arrangement & Piano Roll**. Select an FM note and tap **FM** to extract, edit, save or apply instruments. In **More**, choose **Save editable project** to share a portable `.vgmstudio` file that embeds the original music and your note/instrument edits, lane layout and mute/solo mix. Use the same Open button to reopen it. **Export edited WAV** renders the arrangement and current mute/solo mix without altering the original music. Genesis arrangements and edited exports support up to 20 minutes. The original WAV preview and playback-only formats still use the first minute.

GitHub Actions runs the host audio/project regression suite and packages an unsigned iPhone IPA for Feather. Use bundle identifier `com.ralphistic.vgmstudio`. Do not commit personal music fixtures.

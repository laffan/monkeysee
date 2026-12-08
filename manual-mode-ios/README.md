# monkeysee, manual mode for iOS

An iPhone and iPad app for recording feature clips by hand, the iOS
version of the Mac app in `../manual-mode-macos`. You keep a list of
features per app you film, tap one, start a screen broadcast, show the
feature in the app, stop, then trim the clip (and cut parts out of the
middle) and it's saved under the feature's name. Saved clips can be
opened again later to change the trim and cuts.

iOS doesn't let one app record a frame over another, so where the Mac app
records what's inside its frame, this one records the whole screen
through a ReplayKit broadcast: monkeysee comes with a Broadcast Upload
Extension that iOS runs while the broadcast is on, and that extension
writes the video for the app to pick up.

Agent mode (scripted clips recorded in Chromium) is in `../agent-mode`.

> Not built or run yet: this was written without a Mac or Xcode. Expect
> to fix a compile error or two on the first build, and check the points
> under "Untested" on a device.

## Build and run

Needs Xcode 16 or later and an iPhone or iPad on iOS 17 or later. Screen
broadcasts don't work in the Simulator, so run it on a device.

1. Open `manual-mode-ios/MonkeySee.xcodeproj` in Xcode.
2. Select the project (the blue icon) > MonkeySee target > Signing &
   Capabilities and pick your Team. Do the same for the
   MonkeySeeBroadcast target.
3. Set up the App Group (next section).
4. Pick your device and press Run (⌘R).

### Bundle IDs and the App Group

The app and its extension share files through an App Group, so both need
the same group and IDs that your team can register. Out of the box:

| | Value | Where it's set |
|---|---|---|
| App bundle ID | `com.natelaffan.monkeysee.ios` | Build setting `MONKEYSEE_BUNDLE_ID` on the project |
| Extension bundle ID | `com.natelaffan.monkeysee.ios.broadcast` | `$(MONKEYSEE_BUNDLE_ID).broadcast`, follows the one above |
| App Group | `group.com.natelaffan.monkeysee` | Build setting `MONKEYSEE_APP_GROUP` on the project, and `Config/*.entitlements` |

If you keep these, Xcode's automatic signing should register the IDs and
the group with your team on the first build. If you change the bundle ID,
change `MONKEYSEE_BUNDLE_ID` (project > Build Settings, under
User-Defined) and the extension follows. If you change the group, change
it in three places: `MONKEYSEE_APP_GROUP`, and App Groups under Signing &
Capabilities for both targets (that edits the two `.entitlements` files).

The extension's bundle ID must start with the app's, and Xcode registers
the App Group under your team. A paid Apple Developer Program team
supports App Groups; it's not certain that a free personal team does. If
the app says it "can't open its shared folder", the group isn't set up
the same way in both targets.

## Using it

The window is split like the Mac app: projects and features in a sidebar
on the left, and the editor filling the rest. On iPhone the sidebar is
the first screen and the editor opens over it.

- **Projects.** One project per app you film, each with its own
  features. The folder button at the top of the sidebar switches, adds,
  renames and deletes projects.
- **Features.** Type a name under the list and press Done. Tap a feature
  to open it in the editor: its new take if one is waiting, otherwise its
  saved clip, otherwise a Record button. Touch and hold for Record,
  Rename, Share clip and Delete clip; Edit at the top right reorders and
  deletes features. "New take to trim" and the film icon show where each
  feature stands.
- **Recording.** The red button on a feature's row (or Record in the
  editor) opens a sheet with Start broadcast. That opens iOS's own
  broadcast sheet with monkeysee picked; tap Start Broadcast there and
  iOS counts down 3, 2, 1. Then switch to the app you're filming and show
  the feature.
- **Countdown.** The first 3 seconds of the broadcast (0 to 10, set at
  the bottom of the sidebar) are left out of the take, so switching apps
  isn't in it. It's the iOS version of the Mac app's countdown.
- **Stopping.** Tap the red indicator at the top of the screen (or the
  record button in Control Center) and stop the broadcast, or come back
  to monkeysee and press Stop. Stop in monkeysee ends the broadcast, and
  iOS shows an alert saying it stopped; that's expected. The finished
  take opens in the editor.

### The editor

The video plays at the top, without the system controls (tap it to play
or pause). Under it are the transport, a time ruler, the trim bar and the
Keys track. Playback stays between the trim handles and jumps over cuts,
so it plays the clip as it will be saved; "Clip" next to the time is its
length after the cuts.

- **Trim.** Drag the yellow handles. The frame you're on shows above.
- **Cut out the middle.** Move the white playhead (drag on the ruler or
  the filmstrip, or step a frame with the arrows), then Cut: a red
  one-second part starting there is left out. Drag its white handles to
  set where it starts and ends, or Remove cut to put it back.
- **Key captions.** iOS doesn't let an app see keys pressed in other
  apps, so keys are added here. With a hardware keyboard connected (iPad
  keyboard, Magic Keyboard, Bluetooth), turn on Capture keys and press
  the shortcuts you used: each is added at the playhead, or where the
  clip is while it plays, so you can play the take and press along.
  Without a keyboard, Add keys picks the modifiers and key by tapping.
  They show the same keys as the Mac app and agent mode (shortcuts with
  ⌘ ⌃ ⌥, keys like ↩ esc and the arrows, and a modifier tapped on its
  own, "Shift × 2"), in the same pill near the bottom. Each caption is a
  block on the Keys track: drag it to move it, tap it and drag its white
  handles to change how long it shows, or Change keys and Remove. A
  caption over a cut is shortened by the cut.
- **Undo.** The arrows at the right undo and redo trims, cuts and keys;
  a drag counts as one step. Revert to saved (in the ⋯ menu) goes back to
  the clip as it was saved.
- **Save.** Exports the clip with the captions drawn in. A take becomes
  the feature's clip; a saved clip is exported again. Discard take (the
  trash button) deletes a take; Delete clip in the ⋯ menu deletes a clip
  and its original. Switching to another feature with unsaved changes
  asks first.
- **Keyboard.** Space plays and pauses, ← → step a frame, ⌘← ⌘→ go to
  the trim's start and end, ⌘B cuts, ⌫ removes the picked cut or
  caption, esc lets go of it, ⌘Z and ⇧⌘Z undo and redo, ⌘S saves, ⇧⌘K
  turns on Capture keys. While keys are captured, these shortcuts become
  captions instead (space still plays); tap Capturing keys to stop.
- **Other takes and clips.** Takes without a feature (a broadcast
  started from Control Center), older takes of a feature and takes of
  other projects are under "Takes to trim"; the editor asks which feature
  to save such a take as. Clips in the project's folder that no feature
  has (after a rename, say) are under "Other clips".

## Defaults

- Clips go to the app's Documents folder, which the Files app shows as
  On My iPhone (or iPad) > monkeysee > `<project>` > `<feature>.mp4`,
  with names lowercased and dashed like the Mac app ("Focus Modes"
  becomes `focus-modes.mp4`). An older clip with the same name is
  replaced; the editor says so first.
- Each clip's untrimmed take and its trim and cuts are kept out of sight
  in the app's Application Support folder (`Originals/<project>/`), so
  the clip can be edited again. They take as much space as the takes
  did. Deleting a clip in monkeysee deletes its original too; deleting it
  in the Files app leaves the original behind until a clip with that name
  is saved again. Clips saved before this change have no original, so
  they're edited from the clip itself.
- H.264 mp4, constant 30 fps, at the screen's own pixel size (for example
  1179 × 2556 on an iPhone 15 Pro, held upright). Turned the right way up
  for the way the device was held when the take started.
- The whole screen is recorded, including the status bar and its red
  recording indicator. There's no cursor on iOS. Keys show only where
  you add them in the editor (see Key captions).
- No audio.
- Every clip is exported once, trimmed or not, because the broadcast
  arrives with a variable frame rate and turned sideways in landscape.

Projects, features and the countdown are kept in the app's preferences.

## How a take gets from the broadcast to the app

1. Tapping a feature writes a "pending take" (feature, project,
   countdown) to the App Group's shared preferences.
2. The broadcast starts. iOS launches `MonkeySeeBroadcast`, which reads
   the pending take and writes the frames to
   `Takes/<id>.mov` in the App Group's folder with H.264, plus
   `Takes/<id>.json` describing the take. The movie is written in
   one-second fragments, so if iOS kills the extension (it has a memory
   limit of about 50 MB) what was recorded up to then can still be
   opened; the app marks such a take "cut short".
3. While it records, the extension writes a heartbeat every second, and
   it posts Darwin notifications when a take starts and finishes. Stop in
   the app posts one back, and the extension finishes the file and ends
   the broadcast.
4. The app lists the finished takes, opens the newest in the editor, and
   exports the kept parts to Documents. When it's saved, the take moves
   to `Originals/` as the clip's original, with the trim and cuts beside
   it as JSON; when it's discarded, it's deleted.

## Untested

Written without Xcode, so none of this has been compiled or run. On the
first device run, check:

- that both targets build and sign with the App Group;
- that the Start broadcast button opens iOS's broadcast sheet (it passes
  its tap to a hidden `RPSystemBroadcastPickerView`; if it doesn't,
  show that picker in `BroadcastButton.swift` and let it take the tap);
- that a take in landscape comes out the right way up (the turn comes
  from ReplayKit's orientation attachment on the first frame; turning the
  device mid-take isn't handled);
- the extension's memory use on a long take, on the largest screen you
  have;
- that pressing a shortcut in the editor adds a caption. Keys are read
  through GameController's `GCKeyboard`, which needs no focus; iPadOS
  keeps some shortcuts (⌘H, ⌘Tab, ⌘Space) for itself, so those never
  arrive. Letters are read as on a US keyboard;
- that the caption in the saved clip sits where the preview shows it,
  near the bottom and the right way up (Core Animation in the export
  puts the origin at the bottom left; if it lands at the top, that's
  the line to flip in `ClipExporter.captionTool`).

## Code

```
MonkeySee/                    the app (SwiftUI)
  MonkeySeeApp.swift          start-up; looks for new takes when the app comes back
  AppModel.swift              projects, features, settings, takes, saving
  RecordView.swift            the sheet with Start broadcast and Stop
  BroadcastButton.swift       wraps the system broadcast picker
  RootView.swift              the sidebar and the editor side by side
  EditorView.swift            the editor: stage, transport, timeline, undo, Save
  Playback.swift              the player that follows the trim and skips cuts
  TimeRuler.swift             seconds along the top of the timeline
  TrimBar.swift               the filmstrip with the yellow handles and red cuts
  CaptionTrack.swift          the Keys track under the trim bar
  KeyCaptions.swift           keyboard listener, the caption pill, the Keys sheet
  ClipLibrary.swift           saved clips, their originals and edits
  ClipExporter.swift          kept parts to constant-30-fps H.264 mp4, captions drawn in
  Slug.swift                  file names, same as the Mac app
  Assets.xcassets/AppIcon     the Mac app's icon at 1024 × 1024
Broadcast/                    the Broadcast Upload Extension
  SampleHandler.swift         ReplayKit entry point, take bookkeeping
  TakeWriter.swift            frames to a fragmented H.264 movie
Shared/                       in both targets
  Handoff.swift               App Group paths, pending take, manifests, Darwin notifications
Config/                       Info.plist additions and entitlements for both targets
```

The project uses synchronized folders (Xcode 16): a Swift file added to
`MonkeySee/`, `Broadcast/` or `Shared/` is part of its targets without
editing the project file. The `Feature` and `Project` types and
`slugify` are copies of the Mac app's, stored the same way.

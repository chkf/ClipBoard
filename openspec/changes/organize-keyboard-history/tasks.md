## 1. Storage and lifecycle

- [x] 1.1 Add categories, filtering and atomic reversible history operations with upgrade coverage.
- [x] 1.2 Bind undo to one keyboard appearance, including dismissal, switching, and independent capture.

## 2. Keyboard interaction

- [x] 2.1 Implement host category management, the strip, expanded selector, row swipes, undo and centered clear confirmation.
- [x] 2.2 Update space, delete and system input-mode switching. Remove custom number and emoji pages and retain native return traits.

## 3. Verification and packaging

- [x] 3.1 Exercise the normal keyboard, legacy history, both signing modes and the new gestures.
- [x] 3.2 Build and verify the installable release assets and installation instructions.

The [release workflow](https://github.com/chkf/ClipBoard/actions/runs/46048896755) passed on both the independent-container and remapped App Group simulators. Both [v1.3.0 IPA downloads](https://github.com/chkf/ClipBoard/releases/tag/v1.3.0) matched their published SHA-256 checksums and contained the keyboard extension.

## 4. Switching back to ordinary history

- [x] 4.1 Preserve the ordinary page during a switch, settle a cold first read together, and keep the system input keys available during slow storage.
- [x] 4.2 Bind one-step undoable bulk clear to a trash-key hold, keep tap confirmation, and repeat backspace in the host field.
- [x] 4.3 Restore the original Chinese keyboard language tag and keep discovery compatible with enabled keyboards from 1.3.0.
- [x] 4.4 Check the first painted record, trash and backspace gestures, system keyboard handoff, and session boundaries in both signing modes, and verify the v1.3.1 installable release.

The first history record appeared on all 124 measured frames in light mode and all 159 in dark mode. The English system keyboard menu showed “Chinese” below Clipboard. The dark-mode test for switching to Apple's emoji keyboard passed on its second run. [Simulator results](https://github.com/chkf/ClipBoard/actions/runs/46103221599)

Both published IPA files matched their SHA-256 checksums and contained the Simplified Chinese keyboard extension. [Clipboard 1.3.1](https://github.com/chkf/ClipBoard/releases/tag/v1.3.1)

## 5. Candidate strip and full-width history

- [x] 5.1 Apply the approved category typography, fixed chevron, wrapped selection and borderless full-width history. Move clear and undo to a category hold and preserve the system switch.
- [x] 5.2 Exercise the new surface, its gestures and its visible switch on both simulator configurations.
- [x] 5.3 Publish and verify both 1.4.0 IPA downloads.
- [x] 5.4 Verify rolling 72-hour retention, expiry at the boundary, renewed copies, protected records and persistence of the retention selection.

Both simulator configurations inserted the short record twice at its trailing edge. The candidate strip and first history record stayed visible throughout both measured keyboard handoffs. [Simulator evidence](https://github.com/chkf/ClipBoard/actions/runs/46131177866)

On both signing configurations, an older database opened read-only with a three-day window and the writable upgrade removed expired ordinary content. Pinned and filed entries survived, a new copy renewed the interval, and a later fifteen-day choice survived reopening. [Upgrade and boundary tests](https://github.com/chkf/ClipBoard/actions/runs/46134042916)

Both published iPhoneOS packages matched their SHA-256 files and contained the Simplified Chinese keyboard extension. The local package carried the private-history flag and the shared-group package used its shared container. [Release verification run](https://github.com/chkf/ClipBoard/actions/runs/46152952556) · [Clipboard 1.4.0 downloads](https://github.com/chkf/ClipBoard/releases/tag/v1.4.0)

## 6. Expanded cards and visible history during keyboard entry

- [x] 6.1 Apply the approved inset, two-column card layout to category browsing and filing.
- [x] 6.2 Keep visible ordinary records on screen through keyboard entry and store reconnection.
- [x] 6.3 Verify card geometry, delayed first reads and frame-by-frame switching on both iOS simulators, including a single-blank-frame negative control.
- [x] 6.4 Publish and verify both 1.4.1 iPhoneOS downloads.

The disclosure, category and two record labels stayed visible on all 100 incoming frames on iPhone 17 and all 115 on iPhone 17 Pro Max. The detector caught a single blank frame inserted before or after the first complete page in the reference sequences. UI tests checked the card margins, paired heights with a wrapped name, and navigation back to the selected records. A delayed database reopen preserved the stored page and inserted an early tap once. [Simulator recordings and test results](https://github.com/chkf/ClipBoard/actions/runs/46170541475)

The release run recorded another 135 incoming frames in light mode and 137 in dark mode with both records continuously visible. Both public IPA downloads matched their SHA-256 files and contained the iPhoneOS keyboard extension in build 69. The local package had the private-container flag. [Release checks](https://github.com/chkf/ClipBoard/actions/runs/46174124304) · [Clipboard 1.4.1](https://github.com/chkf/ClipBoard/releases/tag/v1.4.1)

## 7. Aggregate history and empty system clipboard

- [x] 7.1 Open on 全部 and show each retained record once across cold entry, warm entry and pagination. Preserve filing, undo and the unfiled retention window.
- [x] 7.2 Treat an empty or pending representation as idle. Keep saved rows, clear stale capture errors and retry the same copy when it becomes readable.
- [x] 7.3 Verify the new behaviors in the shared and independent keyboard configurations, then publish and check both iPhoneOS downloads.

The shared and private simulator suites verified cross-folder browsing, paging, a legacy same-name folder and preservation of history after a different app cleared the system clipboard. The release recordings retained the category and both record labels on all 98 incoming frames on iPhone 17 and 118 on iPhone 17 Pro Max. Both public build 74 IPA downloads matched their SHA-256 files and contained the iPhoneOS keyboard extension. [Release checks](https://github.com/chkf/ClipBoard/actions/runs/46353590235) · [Clipboard 1.4.2](https://github.com/chkf/ClipBoard/releases/tag/v1.4.2)

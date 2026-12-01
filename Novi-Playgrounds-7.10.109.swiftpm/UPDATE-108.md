Novi 7.10.108 — source project

Changes
- Recording sidebar: current lecture, Summary/Transcript tabs, live transcript, manual summary update and lecturer question action. Closing the panel only changes visibility. Stop/save remains a separate compact control.
- Upgrade chooser: swipeable feature panels, current-plan marker, page controls, no membership artwork. Paid purchases are still unavailable; no fabricated prices or trial offers.
- Folder uses the supplied PNG unchanged and skips unused generated folder thumbnails.
- Cross-out requires at least seven substantial reversals and much greater path travel. Both raw and committed strokes are checked. At least 85% of a target stroke must lie inside the area and near the cross-out path. Undo behavior is retained.
- Hold feedback now uses UICanvasFeedbackGenerator attached to the drawing view for supported Pencil Pro hardware.
- Auth refresh requests are coalesced. Transient refresh failure preserves the saved refresh token. Late responses cannot replace a signed-out or changed account. Usage and cloud AI retry once after HTTP 401 with a refreshed token.
- Usage retains last figures for the same account, labels unsuccessful refreshes and displays successful update time. Allowance arithmetic is unchanged.
- Lecturer question requests use sufficient live transcript directly; audio snapshot transcription is only a fallback. Temporary generation failures receive one retry; grounding and review checks remain.

Verification
- Changed Swift files pass tree-sitter syntax parsing (not an Apple compiler/typecheck).
- Recorder engine, Practice bank and cover renderer are byte-identical to 7.10.107.
- Folder resource matches the attachment byte for byte.
- Five gesture-policy fixtures pass in a Python model: deliberate cross-out accepted; line, circle, cursive loops and short zigzag rejected. Actual PencilKit behavior still needs iPad testing.
- Server lecturer-question schemas were inspected and match the app's requested fields; no backend changes made.

Limits
No Apple SDK, Swift compiler or connected iPad was available. This is not a compiled or signed binary. Native UI, Pencil haptics, authenticated AI responses and interrupted-network recovery have not been exercised on-device. The exact cause of the reported lecturer-question failure could not be reproduced; identified request-path problems were addressed without claiming a confirmed end-to-end fix.

Try on iPad
Record speech, close/reopen sidebar, keep writing and then stop/save. Try lecturer questions after several complete sentences. Check normal cursive writing, deliberate cross-out and Undo in notebooks and whiteboards. Hold a line until snapping and check haptics on Pencil Pro. Swipe all plan pages. Check usage across network loss/reconnection and account changes.

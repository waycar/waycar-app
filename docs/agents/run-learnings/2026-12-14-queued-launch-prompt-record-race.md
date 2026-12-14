# 2026-12-14 — Queued Launch tests checked the message store too early (#54)

- **Broke:** the weekly iPad run at `58fa63f` failed
  `aNonFlagPresetPrecedesTheFirstMessageAndFollowUpOnceAfterRestore` once in
  7,629 tests: the queued-message store still held a record. The test waited
  for `ScriptedTransport` to count three prompts, but the Composer deletes a
  message's record only after its prompt's answer comes back, a few hops
  later on the main actor. A test race: the record is always deleted.
- **Worked:** red without load: sleep 300 ms in the fake after it records
  the prompt. Three tests with the same shape (that one, both
  `followUpsWaitForTheirLaunchAndSurviveRelaunch` cases and
  `aRealPaneSendWaitsBehindItsLaunchMessagesDuringTheMarkerWrite`) failed;
  with a second `waitUntil` for the empty store they passed, delay or not.
- **Watch out:** second time a fake's count ran ahead of its caller (after
  the herdr-core CREDIT one), so it is now a Known trap and that entry is
  folded.

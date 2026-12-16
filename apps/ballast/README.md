# Ballast

Ballast connects Apple Health and WorkoutKit on iPhone to an MCP client on your Mac. You choose the agent. Keep using Workout on Apple Watch to run and your preferred strength app to lift.

## Connect

1. Tap **Connect Health** and choose which categories to share. A reviewed request does not guarantee access to every type. Revisit individual permissions in Health.
2. Open **Settings → Apple Watch** to allow WorkoutKit scheduling. This permission is separate from reading workouts.
3. Tap the MCP status under **Ballast** to open **Agent access**. Turn on **Ballast MCP** and open **Pair a Mac**. In [Ballast for Mac](../ballast-mac/README.md) choose **Pair iPhone**, compare both codes and confirm on iPhone. Use the same Apple Account and local network. Review [what this shares](../../SECURITY.md).
4. Under **Agent access**, add an agent. Select that ID in **Agent access → Connect an agent** on the Mac. Select only the required reads. Enable **Schedule workouts** separately to let it edit plans. Use **Private HTTP** only for a trusted private worker.
5. For manual review, turn on **Require approval for changes**. Otherwise authorized changes apply automatically. Open **Activity** to undo an eligible schedule change.

## Check delivery

- Tap **Sync now** or pull down to refresh. Tap the time to switch between the last successful Health read and how long ago it finished. A locked iPhone can defer a sync until unlock.
- The bottom card opens the next workout or a request for review. **Settings → Watch schedule** lists all upcoming plans. **Scheduled on Watch** requires WorkoutKit confirmation. Timed runs, walks, rides and swims enter a rolling seven-day window.
- **Activity** shows commands and decisions. **Settings** contains Health and Watch permissions, sync details, optional workout notifications and appearance. For a review after a run, use **Workout notifications → Add read-only agent** and select it in **After a run** on the Mac. Custom HTTPS delivery lives under **Advanced**.
- Revoke one agent under **Agent access**, or turn off MCP to stop sharing. Changes reach the Mac through iCloud. Pause access on the Mac for immediate cutoff.

## Upgrading

Follow the [three-app upgrade](../../infra/drydock/README.md). Existing named clients keep only compatible permissions. Add a grant for any client that relied on the former open-access switch. Review recorded workout access if you previously shared only selected sports. If running was off, tap **Resume Watch scheduling** when ready. Review and re-enable any workout notifications after the upgrade. Stored strength history and supplemental records remain in the private container.

[Gram](../gram/README.md) now owns the food log, widgets and meal shortcuts. [Tare](../tare/README.md) owns scales, held readings and body trends.

# Listen Later device checks

Run `xcodegen generate` after adding files or editing `project.yml`. Run
`swift test --package-path ListenKit` for the package tests and use Product → Test
in the ListenLab scheme for the app tests. Use a normal launch without `LAB_ADD`
or `LAB_RUN` for the checks below.

## Before signing

The provisional private database uses `iCloud.com.arvindang.listenlab`. Confirm
the identifier before provisioning it. If it changes, update both `project.yml`
and `CloudLibrary.identifier`, then regenerate the project.

Check that the app's signing profile includes CloudKit for that container, push
notifications and the existing App Group. The extensions use the App Group only.
Use the development environment for testing. Review and deploy the CloudKit schema
before testing production builds through TestFlight.

## Library and sync

1. Install over a development build that has saved text, a paused article and a
   queue. Check that all three survive the upgrade.
2. Use an iPhone and iPad signed in to the same iCloud account. Check Home → More
   → iCloud Sync on each. Confirm a saved article, feed and queue order reach
   the second device. The status view shows transfers observed this session.
3. Pause midway through a sentence on the phone. After sync, resume on the iPad.
   Seek backwards, pause, and check that the phone picks up the newer position.
4. Save the same URL independently while offline. Reconnect and check for one
   copy. Two independent pastes should remain separate. Remove a queued item on
   one device and confirm it leaves the other queue.

5. On a device with saved articles, sign out of iCloud, then turn iCloud off for the
   app. CloudKit may remove the local copy of synced data. Check what stays, and
   whether it returns after signing back in. Settle this before release.

## Narration

1. Play a short article and queue two more. Allow time for rendering, lock the
   phone and listen through both transitions. Check for stalls and skipped words.
2. Pause, quit and reopen offline. Check the resume point, word highlighting and
   reuse of cached audio. Switch voices and verify the next playback uses the new
   voice. Audio stays on the device and can be regenerated if iOS purges the cache.
3. The cache targets 512 MiB. Older articles are evicted first. A single active
   article can exceed the limit until closed.

## Feeds

1. In Feeds, follow an RSS URL, an Atom site with feed discovery, and an OPML
   file with a duplicate subscription. Confirm that existing stories stay in the
   inbox and the queue is unchanged.
2. Save a truncated entry and check that the reader shows the full article.
   Dismiss another entry and pull to refresh twice. It should stay dismissed.
3. Enable automatic queueing for one subscription. Publish a new item and refresh.
   Check that only the new story is queued and that unsubscribing preserves it.
4. Check refresh after returning to the foreground with a feed older than 30
   minutes. Test background delivery separately with Background App Refresh
   enabled. The 30-minute interval is an earliest request time. iOS decides
   when the task runs.

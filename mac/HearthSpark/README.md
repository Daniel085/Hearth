# Hearth Spark

Suggests who you're close to from Messages, call history, Apple Mail, Contacts and
(optionally) your LinkedIn data export on your Mac, and
writes a small file for Hearth on your iPhone. Everything runs locally. See
[docs/hearth-spark-privacy.md](../../docs/hearth-spark-privacy.md) for exactly what it
reads, sends and keeps.

## The app

```bash
scripts/make-app.sh
```

```bash
open "build/Hearth Spark.app"
```

The app has its own permissions, so Full Disk Access goes to *Hearth Spark* rather than
to your whole terminal. It walks through:

1. **What to read, and permissions.** Switch Messages, Call history or Mail off if you'd
   rather they weren't read; a source that's off is never opened. Switch LinkedIn on
   and choose your unzipped LinkedIn export to add work relationships. It asks for Contacts. For Full Disk Access, open Settings, add Hearth
   Spark with the + button, and reopen the app. Full Disk Access is optional: without it,
   suggestions come from Contacts alone.
2. **Find My People.** Counts who you message and call, on this Mac.
3. **Review.** Everyone it would send, with reasons. Change anyone's closeness from the
   menu on their row, untick anyone to leave them out of the file, and expand "Exact
   file contents" to see the bytes.
4. **Send to iPhone with AirDrop**, or **Save File…**.
5. **Did it arrive?** After AirDrop, the app keeps a temporary copy until you confirm
   Hearth on your iPhone has it, so a failed or invisible AirDrop never loses the file.
   Confirm, and it deletes the copy and checks it's gone. Or send again, or save it
   instead. Quitting with an unconfirmed file asks first.
6. **Done.** Shows what it kept on the Mac, which is nothing after a confirmed AirDrop
   (unless you turned on background updates, below).
   Run it again anytime to refresh your list.

## Keep Hearth up to date (optional)

Off by default. Switch it on in the app's first screen and Hearth Spark reruns itself in
the background every 4 hours (a LaunchAgent inside the app, listed under Login Items),
reporting only the day you were last in touch with each person in Hearth. The files go
through a "Hearth Sync" folder in iCloud Drive, encrypted with a key that only your Mac
and iPhone hold; Hearth Spark writes the file and macOS syncs it.

1. Move *Hearth Spark.app* to Applications first: the background job runs the app from
   where it was when you switched sync on.
2. Turn on **Update Hearth in the background**. If macOS asks, allow it in Login Items.
3. Send Hearth a Spark file once. While sync is on, the file carries the key; the
   review shows that a key is included but hides it.
4. On the iPhone: **People → Updates from Your Mac → Choose Folder…**, and pick
   *Hearth Sync*.

Switching it off removes the background job, the key and the report. To run one round
by hand: `"/Applications/Hearth Spark.app/Contents/MacOS/HearthSparkApp" --sync`.
Details: [docs/hearth-spark-privacy.md](../../docs/hearth-spark-privacy.md#keep-hearth-up-to-date-opt-in).

The build refuses to package the app if it links any networking API
(`scripts/check-no-network.sh`). Hearth Spark doesn't use the internet at all.

The script signs with an Apple Development or Developer ID certificate if your keychain
has one. Otherwise it signs ad hoc, and macOS forgets the app's permissions each time
it's rebuilt. Add a certificate in Xcode → Settings → Accounts → Manage Certificates to
avoid that.

## The command-line tool

Same scan, for scripting and testing. Run it in Terminal (or iTerm), not an editor's or
app's built-in shell: macOS asks for Contacts access on the first run, and only a real
terminal can show that prompt. The terminal also needs Full Disk Access.

```bash
swift run -q hearth-spark
```

```bash
swift run -q hearth-spark --summary
```

```bash
swift run -q hearth-spark --show-json
```

```bash
swift run -q hearth-spark --no-mail
```

```bash
swift run -q hearth-spark --linkedin ~/Documents/LinkedInExport
```

```bash
swift run -q hearth-spark --write ~/Desktop/me.hearthspark
```

With no options it shows the review and writes nothing. `--summary` prints counts only,
with no names. `--no-messages`, `--no-calls` and `--no-mail` leave a source out, unopened. `--linkedin` adds an unzipped LinkedIn export. `--show-json` prints the file's exact contents. `--write` saves the file,
then tells you it's the only thing it kept.

## Test

```bash
swift test
```

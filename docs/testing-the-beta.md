# Testing the Arkiv beta

Thank you for trying Arkiv. This guide takes about 20 minutes and uses only
throw-away files, so nothing personal is at risk. You do not need to do every
step; any part you try helps.

**Before you start:** install Arkiv from the beta release page (the notes
explain the one-time **Open Anyway** step). Note your build from
**Arkiv → About Arkiv**.

## 1. Make test files

Open **Terminal** and paste:

```bash
mkdir -p ~/ArkivBeta && cd ~/ArkivBeta
mkdir -p src/"Folder with spaces" src/Unicode-日本語 many
printf 'hello\n' > src/hello.txt
head -c 2000000 /dev/urandom > src/random.bin
for i in $(seq 1 5000); do echo "$i" > many/f$i.txt; done
ditto -c -k --keepParent src sample.zip
ditto -c -k --keepParent many many.zip
tar -czf sample.tar.gz src
tar -cJf sample.tar.xz src
head -c 5000 sample.zip > broken.zip
open .
```

Everything stays in `~/ArkivBeta`; delete that folder when you are done.

## 2. Open and browse

- [ ] Double-click `sample.zip` (or drop it on Arkiv's welcome window). It opens
      and shows `src` with its folders.
- [ ] Open `many.zip`: scrolling 5,000 entries is smooth; search for `f4999`.
- [ ] Open `sample.tar.gz` and `sample.tar.xz`.
- [ ] Open `broken.zip`: Arkiv reports a problem instead of crashing.

## 3. Extract

- [ ] In `sample.zip`, choose **Extract All** into `~/ArkivBeta/out`: a new
      folder appears and the files match `src`.
- [ ] Extract again into the same place: nothing is overwritten.
- [ ] Drag a single file from Arkiv to the Finder desktop.
- [ ] Start extracting `many.zip`, then press **Cancel**: no half-finished
      folder is left behind.

## 4. Create and test

- [ ] **File → Create Archive…** from `src`: make a ZIP, a 7z and a TAR.XZ.
- [ ] Make a 7z with a password and **encrypted file names**. Reopen it: a wrong
      password is refused, the right one works.
- [ ] Use **Test Archive** on each new archive.

## 5. Finder

- [ ] Right-click `sample.zip` in Finder: the Arkiv actions (or
      **Services**) can extract it. Setup, if needed:
      [Finder integration](finder-sync.md).
- [ ] Do the same with a `.rar` and a `.tar.gz`.
- [ ] **Settings → Default App**: note the app shown for one format, then set Arkiv.
      A file of that format now opens in Arkiv. Its Finder icon changes too (this can
      take a while), unless the row says another app's type is in use.
- [ ] Put the noted app back: select a file of that format, File → Get Info →
      **Open with** → that app → **Change All**. Deleting the test folder does not undo this.

## 6. Look and feel

- [ ] **Settings → Appearance**: try Light, Dark and System, a few accent
      colours and row densities.
- [ ] **Settings → Document Icons**: download one theme and apply it; icons in
      Arkiv change at once.

## 7. Updates

- [ ] **Arkiv → Check for Updates…** says you are up to date (or offers a newer
      build, which installs only after you confirm).

## Reporting what you find

Use the [issue forms](https://github.com/ish4ra/Arkiv/issues/new/choose)
(free GitHub account needed). Include your Arkiv build, macOS version and Mac
model, and the step number from this guide. Archives you made with this guide
are safe to attach; never attach private files or passwords.

Something worked perfectly? That is useful too: mention your Mac and macOS
version in the beta discussion where you found Arkiv.

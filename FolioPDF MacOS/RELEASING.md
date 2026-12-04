# Publish Folio PDF updates

Both apps check the public [FolioPDF GitHub releases](https://github.com/Kur0sio/FolioPDF/releases). They check on launch at most once a day and ask before installing. Users can check anytime under **Folio PDF → Check for Updates** on macOS or **Help → Check for Updates** on Windows.

## First release with the updater

Users of older builds should install **1.1.0** once. On macOS, extract the Mac ZIP and move **Folio PDF.app** to Applications. On Windows, extract the full Windows ZIP and open **Folio PDF.exe**. Keep the executable with its accompanying files. The ASAR and JSON files are for the updater.

The update signature confirms that Folio downloaded a release you signed. macOS Gatekeeper and Windows SmartScreen use their own publisher trust systems. The initial builds are ad hoc signed on macOS and unsigned on Windows.

## Publish your next update

1. Make your changes, then choose a new version number. To publish **1.1.1**, run the following on your Mac.

   ```sh
   mac="$HOME/new programs /FolioPDF/c/outputs/FolioPDF"
   win="$HOME/new programs /FolioPDF win"
   version=1.1.1

   /usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $version" "$mac/Info.plist"
   /usr/libexec/PlistBuddy -c "Set :CFBundleVersion $version" "$mac/Info.plist"
   (cd "$win" && npm version "$version" --no-git-tag-version && npm ci)
   ```

2. Build both copies and sign the release manifest. This needs Node.js 22.13 or later and Xcode command-line tools. The script reads your signing key locally and writes the four release files under `release/v1.1.1`.

   ```sh
   cd "$mac"
   node scripts/prepare-release.cjs "$version" "$win"
   ```

3. Commit and push the source changes you want to share. The macOS project may be checked out at a detached commit. Check `git status --short --branch` before choosing a branch. Change `main` in the command below if the source for this release is on another published branch.

4. On GitHub, create a release named **Folio PDF 1.1.1**, tag it **v1.1.1**, and upload all four files. Select **Set as the latest release**, then publish. You can also run the following from the macOS project after signing in with `gh auth login`. For the first release, use `version=1.1.0` and its corresponding release directory.

   ```sh
   gh release create "v$version" "release/v$version/"* \
     --repo Kur0sio/FolioPDF --target main --latest \
     --title "Folio PDF $version" --notes "Describe what changed in this release."
   ```

5. Open a copy of the preceding version and choose **Check for Updates**. Save any open PDFs before installing. After Folio restarts, check the version by choosing **Check for Updates** again. Publish a higher version to correct a release, since apps reject older version numbers.

The Windows in-app update replaces the application code while keeping the installed Electron runtime. When you change the Electron version, Folio directs users to the full ZIP for that release. New versions of the macOS app replace the entire app bundle.

Keep a secure backup of `~/.config/folio-pdf/release-key.pem`. The release script reads that key and the apps contain its matching public key. If the private key is lost, existing installations will need a new initial build with a new public key.

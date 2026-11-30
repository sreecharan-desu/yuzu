# Code signing (manual)

CI ships an ad-hoc signed `.app` / `.dmg`. Developer ID signing and notarization are a manual step after you download a release build — Apple credentials are not used in GitHub Actions. Sign and notarize on a Mac with your certificates before wider distribution:

```sh
codesign --force --deep --options runtime --sign "Developer ID Application: Your Name (TEAMID)" Yuzu.app
xcrun notarytool submit Yuzu.app.zip --apple-id YOU@example.com --team-id TEAMID --wait
xcrun stapler staple Yuzu.app
```

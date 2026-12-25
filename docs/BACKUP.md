# Backup to Google Drive

Her records and photos are copied to **her own Google Drive** every day, so a lost,
broken or new phone loses nothing.

## What she sees

- **Home:** a card "Turn on backup — your records are only on this phone" until it is on.
  The card comes back if no backup has worked for 3 days.
- **Settings → Backup:** *Turn on backup to Google Drive* (she picks her Google account once),
  then "Last backup: 17 Nov, 9:10 am", *Back up now*, *Bring my data back from a backup*, *Turn off backup*.
- **First screen on a new phone:** *I have a backup — bring my data back* → sign in →
  pick a day → confirm → her shop opens as it was.

## How it works

- **When:** straight after turning it on; then by itself when the app is opened, if the last
  backup is more than 20 hours old. *Back up now* any time. Needs internet; if there is none
  it tries again the next time the app opens.
- **What:** one zip file — `backup.json` (every table of her real shop, as stored) and
  `photos/` (every photo the app saved). The practice shop is not backed up.
- **Where:** the app's private folder in her Drive ("appDataFolder"). It does not show among
  her Drive files, she cannot delete it by accident, and the app can see only its own
  backups — nothing else in her Drive. Storage used shows under Drive → Settings → Manage apps.
- **How many:** the newest 7 are kept. Older ones are removed only after a new one is up.
- **Restore is all-or-nothing:** the file is checked completely first (readable, complete, not
  from a newer app). If anything is wrong, nothing on the phone changes. Photo paths are moved
  to the new phone's folder. A backup made by an older app version restores fine.

## One-time setup (your Google account, same project as Firebase)

1. Firebase console → **Authentication → Sign-in method → Google → Enable**
   (creates the sign-in keys for the app).
2. Google Cloud console (project `bcreations-app-kp-b9aaf`) → **APIs & Services → Library →
   Google Drive API → Enable**.
3. **APIs & Services → OAuth consent screen:** app name *Bcreations*, your email; under
   **Data access** add the scope `.../auth/drive.appdata`; under **Audience** press
   **Publish app** so it says *In production*. Do not leave it in *Testing*: Google then
   cancels the permission after 7 days and daily backups stop until she signs in again.
4. Refresh the app's config so it knows the new keys:
   `firebase apps:sdkconfig ANDROID 1:1045526313923:android:f35cadf29606aeb3839b76 -o android/app/google-services.json`
   (delete the old file first; the command does not overwrite), then rebuild the APK.

The signing key's SHA-1 is already registered, so only APKs signed with your release key can
sign in.

## Checking it (see TEST_PLAN B0d)

Automated: `test/goals/backup_test.dart` (22 tests, with Drive replaced by an in-memory copy).
The real Google sign-in and upload can only be checked on a phone.

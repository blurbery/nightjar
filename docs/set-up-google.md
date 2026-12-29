# Set up Google sign-in

Nightjar has no shared Google Cloud project, so each person who builds it connects it to their own free Google Cloud project.

If you only want to try the interface, choose **Try sample mail** on the welcome screen instead.

## What you need

- A Google account
- Xcode 27.1 or later
- [XcodeGen](https://github.com/yonaskolb/XcodeGen)

## 1. Create a Google Cloud project and enable Gmail

1. Open [Google Cloud Console](https://console.cloud.google.com/) and create a new project.
2. Go to **APIs & Services > Library**.
3. Search for **Gmail API** and select **Enable**.

## 2. Configure the OAuth consent screen

1. Go to **Google Auth Platform** (or **APIs & Services > OAuth consent screen**).
2. Choose **External** as the audience and complete the required app name and contact fields.
3. Under **Data Access** (or **Scopes**), add these scopes:
   - `https://www.googleapis.com/auth/gmail.modify` (required to read, send and organise email)
   - `https://www.googleapis.com/auth/userinfo.profile` (optional, used only for your profile photo)
   - `https://www.googleapis.com/auth/gmail.settings.basic` (optional, used only for sender rules, and requested only when you first use them)
4. Under **Audience > Test users**, add every Gmail address you plan to sign in with.

## 3. Create an iOS OAuth client

1. Go to **Clients** (or **APIs & Services > Credentials > Create Credentials > OAuth client ID**).
2. Set **Application type** to **iOS**.
3. Set **Bundle ID** to `io.github.blurbery.opalmail` (or your own bundle ID if you set `NIGHTJAR_BUNDLE_ID` in `Config/Local.xcconfig`).
4. Create the client and copy its **Client ID** (it ends with `.apps.googleusercontent.com`).

## 4. Add your client ID to the build

Never commit your client ID or signing team. `Config/Local.xcconfig` is ignored by Git.

1. Copy `Config/Local.example.xcconfig` to `Config/Local.xcconfig`.
2. Replace the placeholder values in `Config/Local.xcconfig`:

```xcconfig
NIGHTJAR_GOOGLE_CLIENT_ID = <your-ios-client-id>.apps.googleusercontent.com
DEVELOPMENT_TEAM = <your-apple-team-id>
```

3. Run `xcodegen generate` in the repository root.
4. Open `Nightjar.xcodeproj`, build and run on a simulator or device.
5. Tap **Sign in with Google** and tick the Gmail permission box when Google asks.

For notifications, carry on with [Set up notifications](set-up-notifications.md). Without them, everything else works.

## Common sign-in errors and warnings

- **"Access blocked" or "access denied" (error 403)**: your Google project is in **Testing** mode and your Google account is not listed as a test user. Open your project's consent screen in Google Cloud Console, add your account under **Test users** and try again.
- **"Google hasn't verified this app" warning**: this screen is expected because the Google project belongs to you and has not been submitted for public verification. Choose **Advanced** and continue to your project.
- **"This build has no Google client ID yet"**: `Config/Local.xcconfig` is missing, still contains the word `example`, does not end with `.apps.googleusercontent.com`, or `xcodegen generate` was not run after editing it.
- **"Google didn't accept this sign-in"**: check that your OAuth client's type is **iOS** and its Bundle ID matches the app's bundle identifier exactly.
- **"Nightjar needs permission to read and organise your email"**: the Gmail scope checkbox was left unticked on Google's consent screen. Sign in again and tick it.
- **"Google hasn't allowed Nightjar to set rules"**: the box about email settings and filters was left unticked, or the permission was removed in your Google Account. Tap **Always move to…** again and tick it. If Google doesn't offer it, add the `gmail.settings.basic` scope to your project as in step 2.
- **Asked to sign in again after 7 days**: while an External Google Cloud project stays in **Testing**, Google expires refresh tokens after 7 days. Tap **Sign in** when prompted, or publish the project in Google Cloud Console if you want longer-lived sign-ins.

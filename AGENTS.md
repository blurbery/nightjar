# Opal Mail

A free, open source Gmail client for iPhone Duo, iPhone and iPad.

## Rules

- `design/mockup.html` is the design reference. Open it in a browser.
- Use native SwiftUI bars and system behaviour. Do not copy Gmail's look.
- No ads, paid tier, upgrade prompts, analytics or AI features.
- Email goes only between the device and Google. Request the least Gmail access
  that works (`gmail.modify`, and `userinfo.profile` only for the profile photo) and follow Google's Limited Use policy.
- `gmail.settings.basic` is only for sender rules, because Gmail filters need it. Ask for it the first time someone
  uses them, never at an ordinary sign-in, and keep everything else working if they say no.
- Notifications go through the relay in `relay/`, which may learn only that something changed in an account. Never send
  it an address, a Google sign-in or anything from an email.
- Never commit a client ID, signing team, token or real email. They belong in
  `Config/Local.xcconfig`, which Git ignores. Tests and previews use sample mail.
- The app name lives in one place, `project.yml`.
- `project.yml` generates the Xcode project: run `xcodegen generate` after
  adding or moving files.

## Documentation

- Every change people can see, and every change to sign-in, permissions, stored
  data or how the parts fit together, updates `docs/` in the same pull request.
  `docs/README.md` says which document covers which files.
- Write only what the code does. Use the exact button names. Move a feature out
  of `docs/limitations.md` when it is built.
- If nothing in `docs/` needs to change, add a line to the pull request that
  starts `Docs not needed:` and says why. A check enforces this.

## No regressions

A pull request must not break anything that works. A fix can cause the next bug,
so it gets the same checks as a feature. Before calling any change done:

1. Read the whole diff, then everything that calls or relies on what changed.
2. Try to break it: offline, a lost or refused answer, a slow reply arriving
   late, tapping twice, undo, switching views or folding midway, empty and very
   long lists. Fix what you find and check again.
3. Every bug fix has a test that fails without the fix. Run it against the old
   code to be sure. If a test isn't possible, say why in the pull request.
4. Run the whole test suite on the final commit, not only the new tests: push
   it, then run `scripts/test-app.sh`, which shows the result on the pull
   request as "Build and test". GitHub doesn't run these tests. Don't merge
   an app change without that result. Never delete, skip or loosen a test to
   make it pass.
5. Try the change in the app, along with the features next to it. Check the
   closed and open Duo, light and dark, if people can see it.
6. After a review, check the fixes as carefully as the first version, and run
   steps 1 to 5 again.
7. Say plainly what wasn't checked. Don't merge with a failing check.

## Private notes

The owner's main checkout has a `private/BRIEF.md` that Git ignores, with the
full decisions and plan. Read it if it exists. In a worktree, look in the main
checkout (`git worktree list`). Never copy it into a tracked file.

## Code Review Rules

### Mail safety

- Flag any way an email could be lost, hidden, sent twice, or changed in Gmail without the person asking. Undo must
  reverse only what really changed, and lists must show a change at once without a refresh.
- Loading or prefetching must never mark an email read.

### Regressions

- Flag anything that worked before and would now behave differently without the pull request saying so, any bug fix
  without a test that fails on the old code, and any test that was removed or loosened.

### Privacy and security

- Flag a token, email address or message content that could be logged, written to storage outside the Keychain, or sent
  anywhere but Google. Access tokens go only to Google's API hosts.
- HTML email must never run scripts, or load remote content before the person asks.

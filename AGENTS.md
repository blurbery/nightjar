# Opal Mail

A free, open source Gmail client for iPhone Duo, iPhone and iPad.

## Rules

- `design/mockup.html` is the design reference. Open it in a browser.
- Use native SwiftUI bars and system behaviour. Do not copy Gmail's look.
- No ads, paid tier, upgrade prompts, analytics or AI features.
- Email goes only between the device and Google. Request the least Gmail access
  that works (`gmail.modify`, and `userinfo.profile` only for the profile photo) and follow Google's Limited Use policy.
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
- If nothing in `docs/` needs to change, say why in the pull request.

## Private notes

The owner's main checkout has a `private/BRIEF.md` that Git ignores, with the
full decisions and plan. Read it if it exists. In a worktree, look in the main
checkout (`git worktree list`). Never copy it into a tracked file.

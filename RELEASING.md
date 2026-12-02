# Releasing NoChat4U

A stable release ships through GitHub Releases, Homebrew, and the in-app Sparkle updater. A release candidate (RC) ships as a GitHub prerelease for testers. Both start with a Git tag. Run the commands below from the repository root in the same shell.

## 1. Choose what ships

Fetch the tags and find the **last published stable release**. Older tags include RCs and aliases, so use GitHub’s latest release as the baseline for the notes.

```sh
git fetch origin --tags
previous_tag=$(gh release view --json tagName --jq .tagName)
git status --short --branch --untracked-files=all
git diff --stat
git diff --cached --stat
```

If there are staged, unstaged, or untracked changes, summarize them and confirm which to include before finalizing the scope, notes, commit, or tag. Commit the selected changes explicitly. A tag ships only committed files.

For a stable release, switch to `main` and integrate the remote commits. If the branches have diverged, inspect both sides, merge the intended changes, and review the result before continuing. Monthly proxy certificate renewals and previous releases’ appcast updates can add commits to remote `main`.

```sh
git switch main
git pull --ff-only origin main
# If the pull reports divergence, inspect both sides before merging.
git log --left-right --oneline HEAD...origin/main
```

Choose the version from the requested change. For example, from `v1.1.0`, a patch is `v1.1.1`, a minor release is `v1.2.0`, and the first candidate for that minor is `v1.2.0-rc1`. Set the intended tag and check it is unused. The workflow fills in the app’s bundle version from the tag.

```sh
tag=v1.2.0                 # Example only. Set to the version being released.
git tag --list "$tag"      # Expect no output.
git log --oneline "$previous_tag"..HEAD
git diff --stat "$previous_tag" HEAD
```

## 2. Prepare the release description

Review the full diff and merged PRs from `$previous_tag` through the commit being tagged. Group related commits into user-visible changes. Include relevant fixes and compatibility changes. The stable workflow uploads the archive and sets the title. The maintainer supplies the description.

```sh
notes_file=$(mktemp)
printf '## What’s new in %s\n\n- \n\n[Full changelog](https://github.com/miguel-mpm/NoChat4U/compare/%s...%s)\n' \
  "${tag#v}" "$previous_tag" "$tag" > "$notes_file"
"${EDITOR:-vi}" "$notes_file"
```

For an example of the level of detail, see the [v1.1.0 release notes](https://github.com/miguel-mpm/NoChat4U/releases/tag/v1.1.0).

## 3. Push the tag and follow the build

**Stable release.** From the reviewed `main` commit, push the branch and its new tag together. A stable tag uses the format `vX.Y.Z`.

```sh
git tag "$tag" HEAD
git push --atomic origin refs/heads/main "refs/tags/$tag"
workflow=release.yml
```

**Release candidate.** Set `tag` to the candidate’s full tag before preparing its notes. Tag the reviewed commit on the candidate branch. The tag push alone starts the RC build. Each subsequent candidate gets the next suffix, such as `-rc2`.

```sh
git tag "$tag" HEAD
git push origin "refs/tags/$tag"
workflow=release-candidate.yml
```

Find the run for that workflow and tag. If GitHub has just received the push, repeat the lookup until it returns an ID.

```sh
run_id=$(gh run list --workflow "$workflow" --branch "$tag" --limit 1 \
  --json databaseId --jq '.[0].databaseId // empty')
gh run watch "$run_id" --exit-status
```

Both workflows use a self-hosted macOS runner. They substitute the version and feedback token, archive the Release scheme for Apple Silicon and Intel, export the Developer ID–signed app, submit it to Apple for notarization, staple the accepted ticket, and package `NoChat4U-$tag.zip`.

| Destination | Stable | Release candidate |
| --- | --- | --- |
| GitHub Releases | Publishes the ZIP as a regular release | Publishes the ZIP as a prerelease with the candidate version and build ID |
| Homebrew | Pushes the version, ZIP URL, and SHA-256 to `Casks/nochat4u.rb` in `miguel-mpm/homebrew-tap` | Testers download the ZIP from GitHub |
| Sparkle | Signs the final ZIP, prepends its entry to `appcast.xml`, and pushes a follow-up commit to `main` | The feed continues to offer the stable release |

After an RC is approved for release, choose the final commit on `main` and follow the stable steps with a fresh `vX.Y.Z` tag. The stable workflow builds the app with the final version.

## 4. Publish the notes and verify distribution

Once the stable GitHub release exists, publish the prepared description and read it back with the archive details.

```sh
gh release edit "$tag" --notes-file "$notes_file"
gh release view "$tag" --json tagName,isDraft,isPrerelease,body,assets,url
gh release view --json tagName --jq .tagName
```

Confirm the latest release is the intended stable tag, the description covers changes since the last stable version, and the uploaded asset is named `NoChat4U-$tag.zip`. For an RC, inspect the tagged release directly and confirm `isPrerelease` is true. Its workflow supplies the default testing description.

For a stable release, check the two update channels after the workflow finishes.

```sh
gh api -H 'Accept: application/vnd.github.raw+json' \
  repos/miguel-mpm/homebrew-tap/contents/Casks/nochat4u.rb
git pull --ff-only origin main
feed_url=$(/usr/libexec/PlistBuddy -c 'Print :SUFeedURL' NoChat4U/Info.plist)
curl -fsSL "$feed_url" | xmllint --xpath '/rss/channel/item[1]' -
```

- **Homebrew** — match the cask version and URL to the release. Its SHA-256 must equal the GitHub asset’s `digest` after removing the `sha256:` prefix.
- **Sparkle** — check the first public feed item for the new version, release notes link, ZIP URL, EdDSA signature, and byte length. Match the length to the GitHub asset’s `size`. For an end-to-end check, open an older released copy on a supported Mac and choose **Check for Updates** from its menu.

## If a release stops partway through

- **Queued build** — check that the repository’s self-hosted macOS runner is online and available.
- **Build or notarization failure** — inspect `gh run view "$run_id" --log-failed`. Check the signing profile or Apple credentials for the failed step. After fixing a transient runner or credential issue before publication, use `gh run rerun "$run_id" --failed` and watch the run again. A source change needs a new commit and tag.
- **GitHub release exists but an update channel is stale** — check the Homebrew and Sparkle steps individually. The workflow publishes GitHub first, Homebrew second, and Sparkle last. Compare each destination with the **already published ZIP** before repairing the missing entry. Rebuilding can change the ZIP’s bytes, which changes both its checksum and its Sparkle signature.
- **An older app does not immediately offer the update** — check the public feed URL from that copy’s `Contents/Info.plist` and the installed `CFBundleVersion`. If the public feed still shows the previous item, recheck after its HTTP cache expires. If the new item is present, compare its version and minimum macOS requirement with the installed copy and Mac.

## Runner configuration

| Purpose | GitHub Actions secrets |
| --- | --- |
| Developer ID signing and temporary keychain | `BUILD_CERTIFICATE_BASE64`, `P12_PASSWORD`, `BUILD_PROVISION_PROFILE_BASE64`, `KEYCHAIN_PASSWORD` |
| Apple notarization | `APPLE_ID`, `APPLE_APP_PASSWORD`, `DEVELOPER_TEAM_ID` |
| In-app feedback | `FEEDBACK_TOKEN` |
| Homebrew tap write access | `HOMEBREW_TAP_TOKEN` |
| Sparkle archive signing | `SPARKLE_ED_PRIVATE_KEY`, paired with `SUPublicEDKey` in the shipped app |

The workflow token needs repository contents write access to publish releases and push the stable appcast. The monthly proxy TLS certificate renewal runs independently of app signing and publication.

See the [stable workflow](.github/workflows/release.yml), [RC workflow](.github/workflows/release-candidate.yml), [notarization script](scripts/notarize_and_staple.sh), [Homebrew publisher](scripts/update_homebrew.sh), [Sparkle publisher](scripts/update_appcast.sh), and [proxy certificate renewal](.github/workflows/renew-cert.yml).

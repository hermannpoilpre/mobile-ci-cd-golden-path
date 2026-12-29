// Golden Path semantic-release configuration.
//
// Copy this file to the repository root (or to the working-directory passed to
// reusable-release.yml). The reusable workflow sets RELEASE_PLATFORM and
// DRY_RUN; semantic-release runs the Fastlane dry-run or live release lane
// during its prepare phase, before any tag or GitHub Release is published.

const platform = process.env.RELEASE_PLATFORM || "android";
const supportedPlatforms = ["ios", "android"];

if (!supportedPlatforms.includes(platform)) {
  throw new Error(
    `Unsupported RELEASE_PLATFORM "${platform}". Expected one of: ${supportedPlatforms.join(", ")}.`,
  );
}

const serverUrl = process.env.GITHUB_SERVER_URL || "https://github.com";
const repository = process.env.GITHUB_REPOSITORY;

module.exports = {
  branches: ["main"],
  ...(repository ? { repositoryUrl: `${serverUrl}/${repository}` } : {}),
  tagFormat: "v${version}",
  plugins: [
    "@semantic-release/commit-analyzer",
    "@semantic-release/release-notes-generator",
    [
      "@semantic-release/exec",
      {
        // Keep ${nextRelease.version} literal: semantic-release templates it.
        prepareCmd: "bundle exec fastlane beta_" + platform + " version:${nextRelease.version}",
      },
    ],
    "@semantic-release/github",
  ],
};

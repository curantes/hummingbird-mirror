#!/usr/bin/env bash
# Add a commit with one changed file to a branch through the GitHub API.
# GitHub signs the commits made there, whatever token makes them, while
# commits that a workflow makes with git stay unsigned.
#
# <parent> is the commit to build on. The branch is created there, or moved
# there if that loses no commits: a run that stopped halfway can leave an
# empty branch behind. Nothing changes locally.
#
# Usage: GH_TOKEN=<token> GH_REPO=<owner/repo> \
#          commit-signed.sh <branch> <parent> <file> <headline> <body>
set -euo pipefail

if [ "$#" -ne 5 ]; then
  echo "usage: commit-signed.sh <branch> <parent> <file> <headline> <body>" >&2
  exit 2
fi
BRANCH="$1" PARENT="$2" FILE="$3" HEADLINE="$4" BODY="$5"
REFS="repos/${GH_REPO:?}/git"

die() {
  echo "::error::$*" >&2
  exit 1
}

HEAD="$(gh api "$REFS/matching-refs/heads/$BRANCH" \
  | jq -r --arg ref "refs/heads/$BRANCH" '.[] | select(.ref == $ref) | .object.sha')"
if [ -z "$HEAD" ]; then
  jq -n --arg ref "refs/heads/$BRANCH" --arg sha "$PARENT" '{$ref, $sha}' \
    | gh api -X POST "$REFS/refs" --silent --input -
elif [ "$HEAD" != "$PARENT" ]; then
  # Without force GitHub only fast-forwards.
  jq -n --arg sha "$PARENT" '{$sha, force: false}' \
    | gh api -X PATCH "$REFS/refs/heads/$BRANCH" --silent --input - \
    || die "$BRANCH has commits that $PARENT doesn't; if it has no pull request, delete it"
fi

# Fails if the branch isn't at <parent>, so nobody's commits get lost.
# shellcheck disable=SC2016 # GraphQL variables
QUERY='mutation($input: CreateCommitOnBranchInput!) {
  createCommitOnBranch(input: $input) { commit { oid signature { isValid } } }
}'
if ! RESULT="$(base64 -w0 "$FILE" \
  | jq -Rs --arg query "$QUERY" --arg repo "$GH_REPO" --arg branch "$BRANCH" --arg parent "$PARENT" \
    --arg file "$FILE" --arg headline "$HEADLINE" --arg body "$BODY" '{
      $query,
      variables: { input: {
        branch: { repositoryNameWithOwner: $repo, branchName: $branch },
        expectedHeadOid: $parent,
        message: { $headline, $body },
        fileChanges: { additions: [{ path: $file, contents: . }] }
      } }
    }' \
  | gh api graphql --input -)"; then
  die "Could not commit to $BRANCH"
fi

OID="$(jq -er '.data.createCommitOnBranch.commit.oid' <<< "$RESULT")"
jq -e '.data.createCommitOnBranch.commit.signature.isValid == true' <<< "$RESULT" > /dev/null \
  || die "GitHub didn't sign $OID on $BRANCH"
echo "$BRANCH is at $OID"

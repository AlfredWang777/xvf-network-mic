#!/bin/zsh
set -euo pipefail

project_root=${0:A:h:h}
configuration=${1:-release}
if [[ $# -gt 1 || "$configuration" != "debug" && "$configuration" != "release" ]]; then
  print -u2 -- "usage: build_xvf_network_mic_app.sh [debug|release]"
  exit 64
fi

dist_dir=${XVF_NETWORK_MIC_DIST_DIR:-"$project_root/dist"}
if [[ "$dist_dir" != /* || "$dist_dir" == / ]]; then
  print -u2 -- "XVF_NETWORK_MIC_DIST_DIR must be an absolute non-root path"
  exit 64
fi
mkdir -p "$dist_dir"
lock_dir="$dist_dir/.xvf-network-mic-build.lock"
if ! mkdir "$lock_dir" 2>/dev/null; then
  print -u2 -- "another XVF Network Mic build owns <dist>/.xvf-network-mic-build.lock"
  exit 75
fi
trap 'rmdir "$lock_dir" 2>/dev/null || true' EXIT
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 143' TERM
bundle_path="$dist_dir/XVF 网络麦克风.app"
archive_path="$dist_dir/XVF-Network-Mic.app.zip"
canonical_manifest_path="$archive_path.manifest.json"
releases_dir="$dist_dir/.xvf-network-mic-releases"
current_release_link="$dist_dir/.xvf-network-mic-current"
source_plist="$project_root/XVFNetworkMicBundle/Info.plist"
bundle_version=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$source_plist")
bundle_build=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$source_plist")
build_timestamp=$(/bin/date -u '+%Y-%m-%dT%H:%M:%SZ')
filename_timestamp=$(/bin/date -u '+%Y%m%dT%H%M%SZ')
source_scope=(
  Package.swift
  Sources
  Packages
  XVFNetworkMicBundle
  scripts/build_xvf_network_mic_app.sh
)
if ! git_sha=$(/usr/bin/git -C "$project_root" rev-parse --verify 'HEAD^{commit}'); then
  print -u2 -- "cannot resolve the source Git commit"
  exit 69
fi
short_git_sha=${git_sha[1,12]}
if ! git_status=$(/usr/bin/git -C "$project_root" status \
  --porcelain=v1 \
  --untracked-files=all \
  -- "${source_scope[@]}"); then
  print -u2 -- "cannot inspect the source Git status"
  exit 69
fi
if [[ -n "$git_status" ]]; then
  git_dirty=true
  dirty_suffix=-dirty
else
  git_dirty=false
  dirty_suffix=
fi
safe_version=${bundle_version//[^A-Za-z0-9._-]/_}
safe_build=${bundle_build//[^A-Za-z0-9._-]/_}
archive_stem="XVF-Network-Mic-${safe_version}-build${safe_build}-${short_git_sha}${dirty_suffix}-${filename_timestamp}"
versioned_archive_path="$dist_dir/$archive_stem.app.zip"
versioned_manifest_path="$dist_dir/$archive_stem.manifest.json"
staging_root=$(mktemp -d /tmp/xvf-network-mic-build.XXXXXX)
[[ "$staging_root" == /tmp/xvf-network-mic-build.* ]] || exit 1
staging_bundle="$staging_root/XVF 网络麦克风.app"
staging_archive="$staging_root/XVF-Network-Mic.app.zip"
staging_release_manifest="$staging_root/$archive_stem.manifest.json"
roundtrip_root="$staging_root/roundtrip"
roundtrip_bundle="$roundtrip_root/XVF 网络麦克风.app"
contents_path="$staging_bundle/Contents"
publish_bundle="$dist_dir/.xvf-network-mic-bundle.$$.tmp"
release_staging="$releases_dir/.$archive_stem.$$.tmp"
release_path="$releases_dir/$archive_stem"
versioned_archive_link_tmp="$dist_dir/.${versioned_archive_path:t}.$$.tmp"
versioned_manifest_link_tmp="$dist_dir/.${versioned_manifest_path:t}.$$.tmp"
canonical_archive_link_tmp="$dist_dir/.${archive_path:t}.$$.tmp"
canonical_manifest_link_tmp="$dist_dir/.${canonical_manifest_path:t}.$$.tmp"
current_release_link_tmp="$dist_dir/.xvf-network-mic-current.$$.tmp"

cleanup() {
  if [[ -n ${staging_root:-} && "$staging_root" == /tmp/xvf-network-mic-build.* ]]; then
    rm -rf "$staging_root"
  fi
  if [[ -n ${publish_bundle:-} && "$publish_bundle" == "$dist_dir"/.xvf-network-mic-bundle.*.tmp ]]; then
    rm -rf "$publish_bundle"
  fi
  if [[ -n ${release_staging:-} && "$release_staging" == "$releases_dir"/.*.tmp ]]; then
    rm -rf "$release_staging"
  fi
  rm -f \
    "${versioned_archive_link_tmp:-}" \
    "${versioned_manifest_link_tmp:-}" \
    "${canonical_archive_link_tmp:-}" \
    "${canonical_manifest_link_tmp:-}" \
    "${current_release_link_tmp:-}" 2>/dev/null || true
  if [[ -n ${lock_dir:-} && "$lock_dir" == "$dist_dir/.xvf-network-mic-build.lock" ]]; then
    rm -rf "$lock_dir"
  fi
}

trap cleanup EXIT
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 143' TERM

clear_local_xattrs() {
  local target=$1
  /usr/bin/xattr -rd 'com.apple.fileprovider.fpfs#P' "$target" 2>/dev/null || true
  /usr/bin/xattr -rd com.apple.FinderInfo "$target" 2>/dev/null || true
  /usr/bin/xattr -rd com.apple.ResourceFork "$target" 2>/dev/null || true
  /usr/bin/xattr -cr "$target"
}

sha256_of() {
  local result
  result=$(/usr/bin/shasum -a 256 "$1")
  print -r -- "${result%% *}"
}

binary_metadata() {
  XVF_BINARY_PATH="$1" /usr/bin/python3 - <<'PY'
import hashlib
import json
import os
from pathlib import Path

path = Path(os.environ["XVF_BINARY_PATH"])
if not path.is_file():
    print(json.dumps({"present": False}, sort_keys=True, separators=(",", ":")))
    raise SystemExit(0)
digest = hashlib.sha256()
with path.open("rb") as stream:
    for chunk in iter(lambda: stream.read(1024 * 1024), b""):
        digest.update(chunk)
metadata = path.stat()
print(
    json.dumps(
        {
            "present": True,
            "bytes": metadata.st_size,
            "sha256": digest.hexdigest(),
        },
        sort_keys=True,
        separators=(",", ":"),
    )
)
PY
}

print_redacted_log() {
  local path=$1
  local descriptor=$2
  XVF_LOG_PATH="$path" \
  XVF_PROJECT_ROOT="$project_root" \
  XVF_DIST_DIR="$dist_dir" \
  XVF_STAGING_ROOT="$staging_root" \
  /usr/bin/python3 - "$descriptor" <<'PY'
import os
from pathlib import Path
import re
import sys

path = Path(os.environ["XVF_LOG_PATH"])
text = path.read_text(encoding="utf-8", errors="replace")
replacements = {
    os.environ["XVF_PROJECT_ROOT"]: "<source-root>",
    os.environ["XVF_DIST_DIR"]: "<dist>",
    os.environ["XVF_STAGING_ROOT"]: "<staging>",
    str(Path.home()): "<home>",
}
for raw, replacement in sorted(
    replacements.items(), key=lambda item: len(item[0]), reverse=True
):
    text = text.replace(raw, replacement)
pattern = re.compile(
    r"(?<![:/A-Za-z0-9_.-])/(?:[^\s\"'<>:]+/)*[^\s\"'<>:]+"
)
text = pattern.sub("<absolute-path>", text)
stream = sys.stdout if sys.argv[1] == "stdout" else sys.stderr
stream.write(text)
PY
}

verify_codesign_strict() {
  local target=$1
  local label=$2
  local stdout_log="$staging_root/codesign-verify-$label.stdout.log"
  local stderr_log="$staging_root/codesign-verify-$label.stderr.log"
  local exit_code
  if /usr/bin/codesign --verify --deep --strict "$target" \
      >"$stdout_log" 2>"$stderr_log"; then
    exit_code=0
  else
    exit_code=$?
  fi
  print_redacted_log "$stdout_log" stdout
  print_redacted_log "$stderr_log" stderr
  if [[ $exit_code -ne 0 ]]; then
    print -u2 -- "strict codesign verification failed for $label"
    return $exit_code
  fi
}

canonical_bundle_running() {
  XVF_CANONICAL_EXECUTABLE="$bundle_path/Contents/MacOS/XVFNetworkMic" \
  /usr/bin/python3 - <<'PY'
import os
import subprocess
import sys

target = os.path.normpath(os.environ["XVF_CANONICAL_EXECUTABLE"])
completed = subprocess.run(
    ["/bin/ps", "-axo", "pid=,comm="],
    text=True,
    stdout=subprocess.PIPE,
    stderr=subprocess.DEVNULL,
    check=False,
)
if completed.returncode != 0:
    raise SystemExit(2)
for line in completed.stdout.splitlines():
    fields = line.strip().split(None, 1)
    if len(fields) == 2 and os.path.normpath(fields[1]) == target:
        raise SystemExit(0)
raise SystemExit(1)
PY
}

atomic_swap_paths() {
  XVF_SWAP_LEFT="$1" XVF_SWAP_RIGHT="$2" /usr/bin/python3 - <<'PY'
import ctypes
import os

left = os.fsencode(os.environ["XVF_SWAP_LEFT"])
right = os.fsencode(os.environ["XVF_SWAP_RIGHT"])
libc = ctypes.CDLL(None, use_errno=True)
function = libc.renameatx_np
function.argtypes = [
    ctypes.c_int,
    ctypes.c_char_p,
    ctypes.c_int,
    ctypes.c_char_p,
    ctypes.c_uint,
]
function.restype = ctypes.c_int
at_fdcwd = -2
rename_swap = 0x00000002
if function(at_fdcwd, left, at_fdcwd, right, rename_swap) != 0:
    code = ctypes.get_errno()
    raise OSError(code, os.strerror(code))
PY
}

atomic_replace_path() {
  XVF_REPLACE_SOURCE="$1" XVF_REPLACE_DESTINATION="$2" \
  /usr/bin/python3 - <<'PY'
import os

try:
    os.replace(
        os.environ["XVF_REPLACE_SOURCE"],
        os.environ["XVF_REPLACE_DESTINATION"],
    )
except OSError as error:
    raise SystemExit(
        "atomic path replacement failed with errno={}".format(error.errno)
    )
PY
}

collect_source_metadata() {
  XVF_PROJECT_ROOT="$project_root" /usr/bin/python3 - <<'PY'
import hashlib
import json
import os
from pathlib import Path
import re
import stat
import subprocess
import sys


root = Path(os.environ["XVF_PROJECT_ROOT"]).resolve()
scope = [
    "Package.swift",
    "Package.resolved",
    "Sources",
    "Packages",
    "XVFNetworkMicBundle",
    "scripts/build_xvf_network_mic_app.sh",
]


def run(command, cwd=root):
    completed = subprocess.run(
        command,
        cwd=str(cwd),
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        check=False,
    )
    if completed.returncode != 0:
        message = completed.stderr.decode("utf-8", errors="replace")
        message = message.replace(str(root), "<source-root>")
        message = message.replace(str(Path.home()), "<home>")
        message = re.sub(
            r"(?<![:/A-Za-z0-9_.-])/(?:[^\s\"'<>:]+/)*[^\s\"'<>:]+",
            "<absolute-path>",
            message,
        )
        sys.stderr.write(message)
        display = [Path(command[0]).name]
        display.extend(
            "<source-root>" if value == str(root) else value
            for value in command[1:]
        )
        raise SystemExit(
            "metadata command failed ({}): {}".format(
                completed.returncode,
                " ".join(display),
            )
        )
    return completed.stdout


def git(repository, *arguments):
    return run(["/usr/bin/git", *arguments], cwd=repository)


def decode_paths(raw):
    return [os.fsdecode(value) for value in raw.split(b"\0") if value]


def file_sha256(path):
    digest = hashlib.sha256()
    with path.open("rb") as stream:
        for chunk in iter(lambda: stream.read(1024 * 1024), b""):
            digest.update(chunk)
    return digest.hexdigest()


def file_record(repository, relative_path):
    path = repository / relative_path
    try:
        metadata = path.lstat()
    except FileNotFoundError:
        return {
            "path": relative_path,
            "type": "missing-tracked-path",
        }
    mode = format(stat.S_IMODE(metadata.st_mode), "04o")
    if path.is_symlink():
        return {
            "path": relative_path,
            "type": "symlink",
            "mode": mode,
            "target": os.readlink(path),
        }
    if path.is_file():
        return {
            "path": relative_path,
            "type": "file",
            "mode": mode,
            "bytes": metadata.st_size,
            "sha256": file_sha256(path),
        }
    return {
        "path": relative_path,
        "type": "other",
        "mode": mode,
    }


def repository_snapshot(repository, pathspecs):
    separator = ["--", *pathspecs] if pathspecs else []
    tracked = decode_paths(
        git(repository, "ls-files", "-z", "--cached", *separator)
    )
    untracked = decode_paths(
        git(
            repository,
            "ls-files",
            "-z",
            "--others",
            "--exclude-standard",
            *separator,
        )
    )
    records = [
        file_record(repository, path)
        for path in sorted(set(tracked + untracked), key=os.fsencode)
    ]
    tree_digest = hashlib.sha256()
    for record in records:
        encoded = json.dumps(
            record,
            ensure_ascii=False,
            sort_keys=True,
            separators=(",", ":"),
        ).encode("utf-8")
        tree_digest.update(len(encoded).to_bytes(8, "big"))
        tree_digest.update(encoded)

    status_arguments = [
        "status",
        "--porcelain=v1",
        "--untracked-files=all",
    ]
    if pathspecs:
        status_arguments.extend(["--", *pathspecs])
    status_output = git(repository, *status_arguments)
    dirty = bool(status_output.strip())
    diff_arguments = ["diff", "--binary", "--no-ext-diff", "HEAD"]
    if pathspecs:
        diff_arguments.extend(["--", *pathspecs])
    diff = git(repository, *diff_arguments)
    digest = hashlib.sha256()
    digest.update(b"tracked-diff-v1\0")
    digest.update(len(diff).to_bytes(8, "big"))
    digest.update(diff)
    for path in sorted(untracked, key=os.fsencode):
        encoded = json.dumps(
            file_record(repository, path),
            ensure_ascii=False,
            sort_keys=True,
            separators=(",", ":"),
        ).encode("utf-8")
        digest.update(b"untracked-v1\0")
        digest.update(len(encoded).to_bytes(8, "big"))
        digest.update(encoded)
    digest.update(b"source-tree-v1\0")
    digest.update(tree_digest.hexdigest().encode("ascii"))
    diff_sha256 = digest.hexdigest()
    return {
        "dirty": dirty,
        "treeSHA256": tree_digest.hexdigest(),
        "diffSHA256": diff_sha256,
    }


def relative_checkout_path(path):
    try:
        return path.resolve().relative_to(root).as_posix()
    except ValueError:
        return "external-checkout/{}".format(path.name)


resolved_path = root / "Package.resolved"
resolved = json.loads(resolved_path.read_text(encoding="utf-8")) if resolved_path.is_file() else {}
pins = {
    item["identity"].lower(): item
    for item in resolved.get("pins", [])
}
dependency_graph = json.loads(
    run(
        [
            "swift",
            "package",
            "--package-path",
            str(root),
            "show-dependencies",
            "--format",
            "json",
        ]
    ).decode("utf-8")
)
dependency_nodes = []


def visit_dependencies(node):
    for dependency in node.get("dependencies", []):
        dependency_nodes.append(dependency)
        visit_dependencies(dependency)


visit_dependencies(dependency_graph)
dependencies = []
seen_identities = set()
for dependency in dependency_nodes:
    identity = dependency["identity"].lower()
    if identity in seen_identities:
        continue
    seen_identities.add(identity)
    path = Path(dependency["path"]).resolve()
    pin = pins.get(identity)
    if pin is None:
        try:
            relative_path = path.relative_to(root).as_posix()
        except ValueError:
            raise SystemExit(
                "local dependency outside the source digest scope: {}".format(
                    identity
                )
            )
        if relative_path != "Packages" and not relative_path.startswith(
            "Packages/"
        ):
            raise SystemExit(
                "local dependency is not covered by Packages/: {}".format(
                    relative_path
                )
            )
        dependencies.append(
            {
                "identity": identity,
                "kind": "local",
                "path": relative_path,
                "coveredBySourceTreeSHA256": True,
            }
        )
        continue

    checkout_commit = git(
        path,
        "rev-parse",
        "--verify",
        "HEAD^{commit}",
    ).decode("utf-8").strip()
    resolved_revision = pin.get("state", {}).get("revision")
    if not resolved_revision or checkout_commit != resolved_revision:
        raise SystemExit(
            "dependency checkout does not match Package.resolved: {}".format(
                identity
            )
        )
    checkout = repository_snapshot(path, [])
    dependencies.append(
        {
            "identity": identity,
            "kind": pin.get("kind", "remoteSourceControl"),
            "location": pin.get("location", dependency.get("url")),
            "resolvedRevision": resolved_revision,
            "checkoutPath": relative_checkout_path(path),
            "checkoutCommit": checkout_commit,
            "checkoutDirty": checkout["dirty"],
            "checkoutTreeSHA256": checkout["treeSHA256"],
            "checkoutDiffSHA256": checkout["diffSHA256"],
        }
    )

root_commit = git(
    root,
    "rev-parse",
    "--verify",
    "HEAD^{commit}",
).decode("utf-8").strip()
source = repository_snapshot(root, scope)
metadata = {
    "source": {
        "gitCommit": root_commit,
        "gitDirty": source["dirty"],
        "scope": scope,
        "scopeDescription": (
            "Git-tracked and non-ignored untracked files under the Swift package "
            "manifests, Sources/, local Packages/, bundle metadata/entitlements, "
            "and this packaging script; ignored files, Tests/, firmware/, docs, "
            "and unrelated tools are excluded."
        ),
        "sourceTreeSHA256": source["treeSHA256"],
        "workingTreeDiffSHA256": source["diffSHA256"],
        "digestAlgorithm": (
            "source-tree-records-v1; dirty diff is Git binary HEAD diff plus "
            "untracked records and the source-tree digest"
        ),
    },
    "dependencies": {
        "packageResolvedSHA256": file_sha256(resolved_path) if resolved_path.is_file() else None,
        "entries": sorted(dependencies, key=lambda item: item["identity"]),
        "coverage": (
            "Local package content is in sourceTreeSHA256. Remote checkouts must "
            "match Package.resolved and include tracked/non-ignored working-tree "
            "and dirty-diff digests."
        ),
    },
    "limitations": [
        "The Swift toolchain is identified by version text, not a byte digest.",
        "The macOS SDK, host OS, environment variables, and ignored SwiftPM build caches are not fully captured.",
        "Git-ignored files in source and dependency trees are excluded and must not be relied on as build inputs.",
        "Tests, firmware, documentation, and unrelated tools are outside this product build-input scope.",
    ],
}
metadata["dependencies"]["digestSHA256"] = hashlib.sha256(
    json.dumps(
        metadata["dependencies"],
        ensure_ascii=False,
        sort_keys=True,
        separators=(",", ":"),
    ).encode("utf-8")
).hexdigest()
metadata["inputDigestSHA256"] = hashlib.sha256(
    json.dumps(
        {
            "source": metadata["source"],
            "dependencies": metadata["dependencies"],
        },
        ensure_ascii=False,
        sort_keys=True,
        separators=(",", ":"),
    ).encode("utf-8")
).hexdigest()
print(
    json.dumps(
        metadata,
        ensure_ascii=False,
        sort_keys=True,
        separators=(",", ":"),
    )
)
PY
}

if canonical_bundle_running; then
  print -u2 -- "canonical XVF Network Mic app is running; build and publication were not started"
  exit 73
else
  running_status=$?
  if [[ $running_status -ne 1 ]]; then
    print -u2 -- "cannot inspect the canonical app process state"
    exit 69
  fi
fi

source_metadata_before=$(collect_source_metadata)
show_bin_before_stderr="$staging_root/show-bin-before.stderr.log"
binary_path_before=$(swift build \
  --package-path "$project_root" \
  -c "$configuration" \
  --show-bin-path 2>"$show_bin_before_stderr")
print_redacted_log "$show_bin_before_stderr" stderr
binary_before_metadata=$(binary_metadata "$binary_path_before/XVFNetworkMic")

build_command=(
  swift build
  --package-path "$project_root"
  -c "$configuration"
  --product XVFNetworkMic
)
build_stdout="$staging_root/swift-build.stdout.log"
build_stderr="$staging_root/swift-build.stderr.log"
if "${build_command[@]}" >"$build_stdout" 2>"$build_stderr"; then
  build_status=0
else
  build_status=$?
fi
print_redacted_log "$build_stdout" stdout
print_redacted_log "$build_stderr" stderr
if [[ $build_status -ne 0 ]]; then
  print -u2 -- "swift build failed with status $build_status"
  exit $build_status
fi
show_bin_after_stderr="$staging_root/show-bin-after.stderr.log"
binary_path=$(swift build \
  --package-path "$project_root" \
  -c "$configuration" \
  --show-bin-path 2>"$show_bin_after_stderr")
print_redacted_log "$show_bin_after_stderr" stderr
binary="$binary_path/XVFNetworkMic"
binary_after_metadata=$(binary_metadata "$binary")
architectures=$(/usr/bin/lipo -archs "$binary")
swift_version_output=$(swift --version 2>&1)
swift_version=${swift_version_output//$'\n'/'; '}
source_metadata_after=$(collect_source_metadata)
if [[ "$source_metadata_before" != "$source_metadata_after" ]]; then
  XVF_SOURCE_METADATA_BEFORE="$source_metadata_before" \
  XVF_SOURCE_METADATA_AFTER="$source_metadata_after" \
  /usr/bin/python3 - <<'PY'
import json
import os
import sys

before = json.loads(os.environ["XVF_SOURCE_METADATA_BEFORE"])
after = json.loads(os.environ["XVF_SOURCE_METADATA_AFTER"])


def changed_paths(left, right, prefix=""):
    if isinstance(left, dict) and isinstance(right, dict):
        for key in sorted(set(left) | set(right)):
            path = "{}.{}".format(prefix, key) if prefix else key
            if key not in left or key not in right:
                yield path
            else:
                yield from changed_paths(left[key], right[key], path)
    elif left != right:
        yield prefix


for path in changed_paths(before, after):
    print("changed build identity field: {}".format(path), file=sys.stderr)
PY
  print -u2 -- "source or dependency inputs changed during the build; rerun"
  exit 75
fi
source_metadata=$source_metadata_after
if ! git_sha_after=$(/usr/bin/git -C "$project_root" rev-parse --verify 'HEAD^{commit}'); then
  print -u2 -- "cannot revalidate the source Git commit"
  exit 69
fi
if [[ "$git_sha_after" != "$git_sha" ]]; then
  print -u2 -- "the source Git commit changed during the build; rerun"
  exit 75
fi

mkdir -p "$contents_path/MacOS" "$contents_path/Resources"
cp "$binary" "$contents_path/MacOS/XVFNetworkMic"
binary_after_sha256=$(
  XVF_BINARY_AFTER_METADATA="$binary_after_metadata" /usr/bin/python3 -c \
    'import json,os; print(json.loads(os.environ["XVF_BINARY_AFTER_METADATA"])["sha256"])'
)
if [[ "$(sha256_of "$contents_path/MacOS/XVFNetworkMic")" != "$binary_after_sha256" ]]; then
  print -u2 -- "staged executable does not match the post-build binary digest"
  exit 74
fi
cp "$source_plist" "$contents_path/Info.plist"
/usr/libexec/PlistBuddy \
  -c "Add :XVFGitCommit string $git_sha" \
  "$contents_path/Info.plist"
/usr/libexec/PlistBuddy \
  -c "Add :XVFBuildTimestampUTC string $build_timestamp" \
  "$contents_path/Info.plist"
/usr/libexec/PlistBuddy \
  -c "Add :XVFBuildConfiguration string $configuration" \
  "$contents_path/Info.plist"
/usr/libexec/PlistBuddy \
  -c "Add :XVFGitDirty bool $git_dirty" \
  "$contents_path/Info.plist"

XVF_MANIFEST_PATH="$contents_path/Resources/build-manifest.json" \
XVF_BUNDLE_VERSION="$bundle_version" \
XVF_BUNDLE_BUILD="$bundle_build" \
XVF_BUILD_TIMESTAMP="$build_timestamp" \
XVF_BUILD_CONFIGURATION="$configuration" \
XVF_GIT_SHA="$git_sha" \
XVF_GIT_DIRTY="$git_dirty" \
XVF_ARCHITECTURES="$architectures" \
XVF_SWIFT_VERSION="$swift_version" \
XVF_SOURCE_METADATA="$source_metadata" \
XVF_SOURCE_METADATA_BEFORE="$source_metadata_before" \
XVF_SOURCE_METADATA_AFTER="$source_metadata_after" \
XVF_BINARY_BEFORE_METADATA="$binary_before_metadata" \
XVF_BINARY_AFTER_METADATA="$binary_after_metadata" \
/usr/bin/python3 - <<'PY'
import hashlib
import json
import os
from pathlib import Path

source_metadata = json.loads(os.environ["XVF_SOURCE_METADATA"])
source_metadata_before = json.loads(os.environ["XVF_SOURCE_METADATA_BEFORE"])
source_metadata_after = json.loads(os.environ["XVF_SOURCE_METADATA_AFTER"])
binary_before = json.loads(os.environ["XVF_BINARY_BEFORE_METADATA"])
binary_after = json.loads(os.environ["XVF_BINARY_AFTER_METADATA"])
inputs_match = source_metadata_before == source_metadata_after
if not inputs_match:
    raise SystemExit("cannot verify provenance: build inputs do not match")
if source_metadata != source_metadata_after:
    raise SystemExit("selected source metadata is not the verified after snapshot")
if not binary_after.get("present") or not binary_after.get("sha256"):
    raise SystemExit("cannot verify provenance: built binary digest is absent")
source = source_metadata["source"]
if source["gitCommit"] != os.environ["XVF_GIT_SHA"]:
    raise SystemExit("source metadata Git commit mismatch")
if source["gitDirty"] != (os.environ["XVF_GIT_DIRTY"] == "true"):
    raise SystemExit("source metadata dirty-state mismatch")

identity = {
    "product": "XVF Network Microphone",
    "bundleIdentifier": "com.voicemem0.xvf-network-mic",
    "bundleVersion": os.environ["XVF_BUNDLE_VERSION"],
    "bundleBuild": os.environ["XVF_BUNDLE_BUILD"],
    "source": source,
    "dependencies": source_metadata["dependencies"],
    "build": {
        "configuration": os.environ["XVF_BUILD_CONFIGURATION"],
        "architectures": os.environ["XVF_ARCHITECTURES"].split(),
        "swiftVersion": os.environ["XVF_SWIFT_VERSION"],
        "command": [
            "swift",
            "build",
            "--package-path",
            ".",
            "-c",
            os.environ["XVF_BUILD_CONFIGURATION"],
            "--product",
            "XVFNetworkMic",
        ],
    },
    "signaturePolicy": {
        "mode": "ad-hoc",
        "identity": "-",
        "hardenedRuntime": True,
        "notarized": False,
    },
}
canonical_identity = json.dumps(
    identity,
    ensure_ascii=False,
    sort_keys=True,
    separators=(",", ":"),
).encode("utf-8")
identity_sha256 = hashlib.sha256(canonical_identity).hexdigest()
manifest = {
    "schema": "xvf-network-mic-build-manifest-v2",
    "identity": identity,
    "identitySHA256": identity_sha256,
    "identityCanonicalization": "SHA-256 of UTF-8 canonical JSON (sorted keys, compact separators)",
    "provenance": {
        "builtAtUTC": os.environ["XVF_BUILD_TIMESTAMP"],
        "verification": {
            "verified": inputs_match,
            "inputsMatch": inputs_match,
            "method": (
                "Canonical source-tree, working-diff, Package.resolved, "
                "dependency checkout, and combined metadata snapshots must "
                "match before and after swift build."
            ),
            "inputsBefore": source_metadata_before,
            "inputsAfter": source_metadata_after,
            "binaryBefore": binary_before,
            "binaryAfter": binary_after,
        },
    },
    "reproducibility": {
        "identityHashExcludesWallClock": True,
        "artifactByteReproducible": False,
        "limitations": source_metadata["limitations"] + [
            "The bundle embeds wall-clock provenance and an ad-hoc code signature, so artifact bytes are not claimed reproducible."
        ],
    },
    "distribution": {
        "ready": False,
        "limitation": (
            "Local ad-hoc build only; it is not Developer ID signed or "
            "Apple-notarized and is not ready for external distribution."
        ),
    },
}
path = Path(os.environ["XVF_MANIFEST_PATH"])
path.write_text(
    json.dumps(manifest, indent=2, sort_keys=True) + "\n",
    encoding="utf-8",
)
PY

identity_sha256=$(/usr/bin/python3 -c \
  'import json,sys; print(json.load(open(sys.argv[1], encoding="utf-8"))["identitySHA256"])' \
  "$contents_path/Resources/build-manifest.json")
/usr/libexec/PlistBuddy \
  -c "Add :XVFBuildIdentitySHA256 string $identity_sha256" \
  "$contents_path/Info.plist"

clear_local_xattrs "$staging_bundle"
codesign_stdout="$staging_root/codesign.stdout.log"
codesign_stderr="$staging_root/codesign.stderr.log"
if /usr/bin/codesign \
  --force \
  --deep \
  --options runtime \
  --entitlements "$project_root/XVFNetworkMicBundle/XVFNetworkMic.entitlements" \
  --sign - \
  "$staging_bundle" >"$codesign_stdout" 2>"$codesign_stderr"; then
  codesign_status=0
else
  codesign_status=$?
fi
print_redacted_log "$codesign_stdout" stdout
print_redacted_log "$codesign_stderr" stderr
if [[ $codesign_status -ne 0 ]]; then
  print -u2 -- "codesign failed with status $codesign_status"
  exit $codesign_status
fi
verify_codesign_strict "$staging_bundle" staged-bundle
/usr/bin/ditto -c -k --norsrc --keepParent \
  "$staging_bundle" \
  "$staging_archive"
mkdir -p "$roundtrip_root"
/usr/bin/ditto -x -k "$staging_archive" "$roundtrip_root"
if [[ ! -d "$roundtrip_bundle" ]]; then
  print -u2 -- "round-trip ZIP did not contain the expected app bundle"
  exit 74
fi
verify_codesign_strict "$roundtrip_bundle" roundtrip-bundle
if [[ "$(sha256_of "$roundtrip_bundle/Contents/MacOS/XVFNetworkMic")" != \
      "$(sha256_of "$contents_path/MacOS/XVFNetworkMic")" ]]; then
  print -u2 -- "round-trip ZIP executable digest mismatch"
  exit 74
fi
if [[ "$(sha256_of "$roundtrip_bundle/Contents/Resources/build-manifest.json")" != \
      "$(sha256_of "$contents_path/Resources/build-manifest.json")" ]]; then
  print -u2 -- "round-trip ZIP build-manifest digest mismatch"
  exit 74
fi

archive_sha256=$(sha256_of "$staging_archive")
binary_sha256=$(sha256_of "$contents_path/MacOS/XVFNetworkMic")
embedded_manifest_sha256=$(sha256_of "$contents_path/Resources/build-manifest.json")
packaged_timestamp=$(/bin/date -u '+%Y-%m-%dT%H:%M:%SZ')
XVF_RELEASE_MANIFEST_PATH="$staging_release_manifest" \
XVF_STAGING_BUNDLE="$roundtrip_bundle" \
XVF_EMBEDDED_MANIFEST_PATH="$contents_path/Resources/build-manifest.json" \
XVF_ARCHIVE_NAME="${versioned_archive_path:t}" \
XVF_CANONICAL_ARCHIVE_NAME="${archive_path:t}" \
XVF_ARCHIVE_SHA256="$archive_sha256" \
XVF_ARCHIVE_BYTES="$(/usr/bin/stat -f '%z' "$staging_archive")" \
XVF_BINARY_SHA256="$binary_sha256" \
XVF_EMBEDDED_MANIFEST_SHA256="$embedded_manifest_sha256" \
XVF_PACKAGED_TIMESTAMP="$packaged_timestamp" \
XVF_ARCHITECTURES="$architectures" \
/usr/bin/python3 - <<'PY'
import hashlib
import json
import os
from pathlib import Path
import subprocess

bundle = os.environ["XVF_STAGING_BUNDLE"]
embedded_manifest = json.loads(
    Path(os.environ["XVF_EMBEDDED_MANIFEST_PATH"]).read_text(encoding="utf-8")
)
canonical_identity = json.dumps(
    embedded_manifest["identity"],
    ensure_ascii=False,
    sort_keys=True,
    separators=(",", ":"),
).encode("utf-8")
actual_identity_sha256 = hashlib.sha256(canonical_identity).hexdigest()
if actual_identity_sha256 != embedded_manifest["identitySHA256"]:
    raise SystemExit("embedded build identity hash does not verify")
inspection = subprocess.run(
    ["/usr/bin/codesign", "-dv", "--verbose=4", bundle],
    text=True,
    stdout=subprocess.PIPE,
    stderr=subprocess.PIPE,
    check=False,
)
if inspection.returncode != 0:
    raise SystemExit("cannot inspect staged code signature")
details = {}
for line in inspection.stderr.splitlines():
    key, separator, value = line.partition("=")
    if separator and key in {
        "CDHash",
        "CodeDirectory v",
        "Format",
        "Identifier",
        "Signature",
        "TeamIdentifier",
    }:
        details[key] = value

manifest = {
    "schema": "xvf-network-mic-release-manifest-v2",
    "identity": embedded_manifest["identity"],
    "identitySHA256": embedded_manifest["identitySHA256"],
    "identityCanonicalization": embedded_manifest[
        "identityCanonicalization"
    ],
    "provenance": {
        "build": embedded_manifest["provenance"],
        "packagedAtUTC": os.environ["XVF_PACKAGED_TIMESTAMP"],
    },
    "artifact": {
        "file": os.environ["XVF_ARCHIVE_NAME"],
        "canonicalAlias": os.environ["XVF_CANONICAL_ARCHIVE_NAME"],
        "bytes": int(os.environ["XVF_ARCHIVE_BYTES"]),
        "sha256": os.environ["XVF_ARCHIVE_SHA256"],
        "architectures": os.environ["XVF_ARCHITECTURES"].split(),
        "executableSHA256": os.environ["XVF_BINARY_SHA256"],
        "embeddedBuildManifestSHA256": os.environ[
            "XVF_EMBEDDED_MANIFEST_SHA256"
        ],
    },
    "signature": {
        "mode": "ad-hoc",
        "identity": "-",
        "hardenedRuntime": True,
        "verified": True,
        "verificationCommand": [
            "codesign",
            "--verify",
            "--deep",
            "--strict",
            "XVF Network Microphone.app",
        ],
        "details": details,
        "notarized": False,
    },
    "roundTrip": {
        "archiveExtracted": True,
        "strictCodeSignatureVerified": True,
        "executableDigestMatched": True,
        "embeddedBuildManifestDigestMatched": True,
        "verificationTarget": "freshly extracted XVF Network Microphone.app",
    },
    "reproducibility": embedded_manifest["reproducibility"],
    "distribution": embedded_manifest["distribution"],
}
Path(os.environ["XVF_RELEASE_MANIFEST_PATH"]).write_text(
    json.dumps(manifest, indent=2, sort_keys=True) + "\n",
    encoding="utf-8",
)
PY

# Build the complete immutable release directory on the destination file
# system. The single current-release symlink switches both canonical aliases.
mkdir -p "$releases_dir"
if [[ -e "$release_path" || -L "$release_path" || \
      -e "$versioned_archive_path" || -L "$versioned_archive_path" || \
      -e "$versioned_manifest_path" || -L "$versioned_manifest_path" ]]; then
  print -u2 -- "refusing to overwrite versioned release artifact: $archive_stem"
  exit 73
fi

if canonical_bundle_running; then
  print -u2 -- "canonical XVF Network Mic app is running; publication was not attempted"
  exit 73
else
  running_status=$?
  if [[ $running_status -ne 1 ]]; then
    print -u2 -- "cannot inspect the canonical app process state"
    exit 69
  fi
fi

/usr/bin/ditto "$staging_bundle" "$publish_bundle"
/bin/chmod -R u+w "$publish_bundle"
clear_local_xattrs "$publish_bundle"
verify_codesign_strict "$publish_bundle" publish-bundle

mkdir "$release_staging"
cp "$staging_archive" "$release_staging/${archive_path:t}"
cp "$staging_release_manifest" "$release_staging/${canonical_manifest_path:t}"
ln "$release_staging/${archive_path:t}" \
  "$release_staging/${versioned_archive_path:t}"
ln "$release_staging/${canonical_manifest_path:t}" \
  "$release_staging/${versioned_manifest_path:t}"
[[ "$(sha256_of "$release_staging/${archive_path:t}")" == "$archive_sha256" ]]
[[ "$(sha256_of "$release_staging/${versioned_archive_path:t}")" == "$archive_sha256" ]]
/bin/mv "$release_staging" "$release_path"

# Check again immediately before the only operation that can replace the app.
if canonical_bundle_running; then
  print -u2 -- "canonical XVF Network Mic app started during publication; bundle was left unchanged"
  exit 73
else
  running_status=$?
  if [[ $running_status -ne 1 ]]; then
    print -u2 -- "cannot revalidate the canonical app process state"
    exit 69
  fi
fi
if [[ -e "$bundle_path" || -L "$bundle_path" ]]; then
  atomic_swap_paths "$publish_bundle" "$bundle_path"
  rm -rf "$publish_bundle"
else
  /bin/mv "$publish_bundle" "$bundle_path"
fi
clear_local_xattrs "$bundle_path"
verify_codesign_strict "$bundle_path" canonical-bundle

ln -s ".xvf-network-mic-releases/$archive_stem/${versioned_archive_path:t}" \
  "$versioned_archive_link_tmp"
ln -s ".xvf-network-mic-releases/$archive_stem/${versioned_manifest_path:t}" \
  "$versioned_manifest_link_tmp"
atomic_replace_path "$versioned_archive_link_tmp" "$versioned_archive_path"
atomic_replace_path "$versioned_manifest_link_tmp" "$versioned_manifest_path"

ln -s ".xvf-network-mic-current/${archive_path:t}" \
  "$canonical_archive_link_tmp"
ln -s ".xvf-network-mic-current/${canonical_manifest_path:t}" \
  "$canonical_manifest_link_tmp"
atomic_replace_path "$canonical_archive_link_tmp" "$archive_path"
atomic_replace_path "$canonical_manifest_link_tmp" "$canonical_manifest_path"

ln -s ".xvf-network-mic-releases/$archive_stem" \
  "$current_release_link_tmp"
atomic_replace_path "$current_release_link_tmp" "$current_release_link"

[[ "$(sha256_of "$versioned_archive_path")" == "$archive_sha256" ]]
[[ "$(sha256_of "$archive_path")" == "$archive_sha256" ]]
XVF_CANONICAL_ARCHIVE="$archive_path" \
XVF_CANONICAL_MANIFEST="$canonical_manifest_path" \
/usr/bin/python3 - <<'PY'
import hashlib
import json
import os
from pathlib import Path

archive = Path(os.environ["XVF_CANONICAL_ARCHIVE"])
manifest = json.loads(
    Path(os.environ["XVF_CANONICAL_MANIFEST"]).read_text(encoding="utf-8")
)
digest = hashlib.sha256()
with archive.open("rb") as stream:
    for chunk in iter(lambda: stream.read(1024 * 1024), b""):
        digest.update(chunk)
if digest.hexdigest() != manifest["artifact"]["sha256"]:
    raise SystemExit("canonical archive and manifest digest do not match")
if archive.stat().st_size != manifest["artifact"]["bytes"]:
    raise SystemExit("canonical archive and manifest byte count do not match")
if manifest.get("roundTrip", {}).get("strictCodeSignatureVerified") is not True:
    raise SystemExit("release manifest lacks round-trip signature verification")
if manifest.get("provenance", {}).get("build", {}).get(
    "verification", {}
).get("verified") is not True:
    raise SystemExit("release manifest provenance is not verified")
PY

print -u2 -- "versioned artifact: <dist>/${versioned_archive_path:t}"
print -u2 -- "SHA-256 manifest: <dist>/${versioned_manifest_path:t}"
print -u2 -- "distribution limitation: ad-hoc signed, not notarized, local use only"
printf '%s\n' "<dist>/${archive_path:t}"

import fs from "node:fs";
import path from "node:path";
import os from "node:os";
import { resolveInvocation, resolveInvocationInfo, verifyKill } from "./admission-evidence.mjs";
import { pathToFileURL } from "node:url";

const ALLOWED_TOOLS = new Set([
  "view_file", "read_file", "list_dir", "find_by_name", "grep_search", "run_command",
  "manage_task", "search_web", "invoke_subagent", "send_message",
  "manage_subagents", "ask_question", "wait", "manage_inbox", "command_status"
]);

// Reviewed agent definitions expose write_file and edit_file; reviewers and
// auditors are deliberately absent. Transcript TypeName is host evidence.
const SCOPED_WRITERS = new Set(["implementer", "game-research", "agent-platform", "creative-director", "level-engineer", "compatibility-repair"]);

const BLOCKED_WRITE_TOOLS = new Set([
  "write_file", "edit_file", "write_to_file", "replace_file_content",
  "multi_replace_file_content", "apply_patch", "create_file", "delete_file",
  "remove_file", "move_file", "copy_file", "rename_file", "append_file",
  "create_directory", "make_directory", "write_pdf"
]);

// Only these content-writing tools may write, and only into a verified nested Git Worktree.
const WORKTREE_WRITE_PATH_FIELDS = Object.freeze({
  write_file: "Path",
  edit_file: "Path"
});

const READ_PATH_FIELDS = Object.freeze({
  view_file: "AbsolutePath",
  read_file: "Path",
  list_dir: "DirectoryPath",
  find_by_name: "SearchDirectory",
  grep_search: "SearchPath"
});

const SENSITIVE_PATH =
  /(^|\/)(?:\.env(?:\.[^/]*)?|\.ssh|\.git|secrets?(?:\.[^/]*)?|credentials?(?:\.[^/]*)?|id_rsa(?:\.pub)?|id_ed25519(?:\.pub)?)(?:\/|$)|\.(?:jks|keystore|pem|key)$/i;
const WORKTREE_PROTECTED_PATH = /(^|\/)\.agents(?:\/|$)/i;

const SHELL_META = /[;&|><$(){}\[\]\r\n\\'"!#*?~]/;
const PROJECT_ROOT = process.env.LS_PROJECT_ROOT ?? "/root/projects/layer-sort";
const WORKTREE_BASE = path.join(PROJECT_ROOT, ".worktrees");

// Task data lives beside the frozen runtime policy, outside agent-writable worktrees.
// A source checkout without task data is read-only by default.
function loadTaskGrants() {
  try { return Object.freeze(JSON.parse(fs.readFileSync(new URL("./task-grants.json", import.meta.url), "utf8"))); }
  catch (error) { if (error.code === "ENOENT") return Object.freeze({}); throw error; }
}
const WORKTREE_TASK_WRITE_ALLOWLISTS = loadTaskGrants();

const MAX_COMMAND_LENGTH = 2048;
const MAX_COMMAND_TOKENS = 64;

function allow() {
  return { decision: "allow" };
}

function deny(reason) {
  return { decision: "deny", reason };
}

function canonicalPath(candidate) {
  let current = path.resolve(candidate);
  const suffix = [];
  for (;;) {
    try {
      const real = fs.realpathSync.native(current);
      return path.join(real, ...suffix.reverse());
    } catch {
      const parent = path.dirname(current);
      if (parent === current) return path.resolve(candidate);
      suffix.push(path.basename(current));
      current = parent;
    }
  }
}

function isWithin(candidate, roots) {
  const resolved = canonicalPath(candidate);
  return roots.some((root) => {
    const base = canonicalPath(root);
    return resolved === base || resolved.startsWith(base + path.sep);
  });
}

function basename(value) {
  return path.posix.basename(value.replaceAll("\\", "/")).toLowerCase();
}

function getWorkspaceRoots(payload) {
  if (!Array.isArray(payload?.workspacePaths)) return [];
  const expectedRoot = canonicalPath(PROJECT_ROOT);
  const includesProjectRoot = payload.workspacePaths.some(
    (item) =>
      typeof item === "string" &&
      path.isAbsolute(item) &&
      canonicalPath(item) === expectedRoot
  );
  if (includesProjectRoot) return [PROJECT_ROOT];

  const registeredWorkspaceRoots = new Set();
  for (const item of payload.workspacePaths) {
    if (typeof item !== "string" || !path.isAbsolute(item)) continue;
    const resolved = path.resolve(item);
    const canonical = canonicalPath(resolved);
    if (resolved !== canonical) continue;

    const worktreeRoot = getRegisteredWorktreeRoot(canonical);
    if (worktreeRoot && canonicalPath(worktreeRoot) === canonical) {
      registeredWorkspaceRoots.add(worktreeRoot);
    }
  }

  return registeredWorkspaceRoots.size === 1 ? [...registeredWorkspaceRoots] : [];
}

function isRegisteredGitWorktree(worktreeRoot) {
  try {
    const absoluteRoot = path.resolve(worktreeRoot);
    if (canonicalPath(absoluteRoot) !== absoluteRoot) return false;

    const rootStat = fs.lstatSync(absoluteRoot);
    if (!rootStat.isDirectory() || rootStat.isSymbolicLink()) return false;

    const marker = path.join(absoluteRoot, ".git");
    const markerStat = fs.lstatSync(marker);
    if (!markerStat.isFile() || markerStat.isSymbolicLink()) return false;

    const markerMatch = /^gitdir:\s*(.+)$/i.exec(fs.readFileSync(marker, "utf8").trim());
    if (!markerMatch) return false;

    const adminRoot = canonicalPath(path.join(PROJECT_ROOT, ".git", "worktrees"));
    const adminDir = canonicalPath(path.resolve(absoluteRoot, markerMatch[1]));
    if (path.dirname(adminDir) !== adminRoot) return false;

    const adminStat = fs.lstatSync(adminDir);
    if (!adminStat.isDirectory() || adminStat.isSymbolicLink()) return false;

    const commonDirFile = path.join(adminDir, "commondir");
    const backlinkFile = path.join(adminDir, "gitdir");
    const commonDirStat = fs.lstatSync(commonDirFile);
    const backlinkStat = fs.lstatSync(backlinkFile);
    if (
      !commonDirStat.isFile() ||
      commonDirStat.isSymbolicLink() ||
      !backlinkStat.isFile() ||
      backlinkStat.isSymbolicLink()
    ) {
      return false;
    }

    const commonDirText = fs.readFileSync(commonDirFile, "utf8").trim();
    const backlinkText = fs.readFileSync(backlinkFile, "utf8").trim();
    if (!commonDirText || !backlinkText) return false;

    const expectedCommon = canonicalPath(path.join(PROJECT_ROOT, ".git"));
    const actualCommon = canonicalPath(path.resolve(adminDir, commonDirText));
    if (actualCommon !== expectedCommon) return false;

    const actualBacklink = canonicalPath(path.resolve(adminDir, backlinkText));
    return actualBacklink === canonicalPath(marker);
  } catch {
    return false;
  }
}

function getRegisteredWorktreeRoot(candidate) {
  const expectedBase = path.resolve(WORKTREE_BASE);
  if (!fs.existsSync(expectedBase) || canonicalPath(expectedBase) !== expectedBase) {
    return null;
  }

  const canonicalCandidate = canonicalPath(candidate);
  if (!isWithin(canonicalCandidate, [expectedBase])) return null;

  const relative = path.relative(expectedBase, canonicalCandidate);
  const segments = relative.split(path.sep).filter(Boolean);
  if (segments.length < 1) return null;

  const worktreeRoot = path.join(expectedBase, segments[0]);
  if (!isRegisteredGitWorktree(worktreeRoot)) return null;
  return isWithin(canonicalCandidate, [worktreeRoot]) ? worktreeRoot : null;
}

function getActiveWorktreeRoot(payload) {
  const workspacePaths = payload?.workspacePaths;
  if (!Array.isArray(workspacePaths) || workspacePaths.length !== 1) return null;

  const [workspacePath] = workspacePaths;
  if (typeof workspacePath !== "string" || !path.isAbsolute(workspacePath)) return null;

  const resolvedWorkspace = path.resolve(workspacePath);
  if (workspacePath !== resolvedWorkspace || canonicalPath(resolvedWorkspace) !== resolvedWorkspace) {
    return null;
  }

  const registeredRoot = getRegisteredWorktreeRoot(resolvedWorkspace);
  return registeredRoot === resolvedWorkspace ? registeredRoot : null;
}

function hasControlCharacters(value) {
  for (const character of value) {
    const codePoint = character.charCodeAt(0);
    if (codePoint <= 0x1f || codePoint === 0x7f) return true;
  }
  return false;
}

function isSafeTaskRelativeFile(candidate) {
  if (
    typeof candidate !== "string" ||
    candidate.length === 0 ||
    candidate.startsWith("/") ||
    candidate.endsWith("/") ||
    candidate.includes("\\") ||
    hasControlCharacters(candidate) ||
    ["*", "?", "[", "]", "{", "}"].some((character) => candidate.includes(character)) ||
    path.posix.normalize(candidate) !== candidate
  ) {
    return false;
  }

  const segments = candidate.split("/");
  if (segments.some((segment) => !segment || segment === "." || segment === "..")) {
    return false;
  }
  if (segments.some((segment) => [".git", ".agents"].includes(segment.toLowerCase()))) {
    return false;
  }
  return !SENSITIVE_PATH.test(candidate) && !WORKTREE_PROTECTED_PATH.test(candidate);
}

export function getTaskWritePolicy(worktreeRoot, taskWriteAllowlists = WORKTREE_TASK_WRITE_ALLOWLISTS) {
  if (!isRegisteredGitWorktree(worktreeRoot)) return null;
  if (
    !taskWriteAllowlists ||
    typeof taskWriteAllowlists !== "object" ||
    Array.isArray(taskWriteAllowlists)
  ) {
    return null;
  }

  const worktreeKey = path.relative(WORKTREE_BASE, worktreeRoot).split(path.sep).join("/");
  if (!worktreeKey || worktreeKey.includes("/") || !Object.hasOwn(taskWriteAllowlists, worktreeKey)) {
    return null;
  }

  const taskPolicy = taskWriteAllowlists[worktreeKey];
  if (fs.existsSync(new URL("../REVOKED", import.meta.url))) return null;
  if (taskPolicy?.expiresAt !== undefined && (!Number.isFinite(Date.parse(taskPolicy.expiresAt)) || Date.parse(taskPolicy.expiresAt) <= Date.now())) return null;
  if (
    !taskPolicy ||
    typeof taskPolicy.taskId !== "string" ||
    !/^[A-Z0-9][A-Z0-9-]{2,63}$/.test(taskPolicy.taskId) ||
    !Array.isArray(taskPolicy.files) ||
    new Set(taskPolicy.files).size !== taskPolicy.files.length ||
    taskPolicy.files.some((candidate) => !isSafeTaskRelativeFile(candidate))
  ) {
    return null;
  }

  return taskPolicy;
}

function evaluateWorktreeWriteTool(toolName, payload, taskWriteAllowlists) {
  const field = WORKTREE_WRITE_PATH_FIELDS[toolName];
  if (!field) return null;

  const worktreeRoot = getActiveWorktreeRoot(payload);
  if (!worktreeRoot) {
    return deny("Writes require exactly one active workspace that is the registered Git Worktree root.");
  }

  const args = payload?.toolCall?.args ?? {};
  const candidate = args[field];
  if (typeof candidate !== "string" || candidate.length === 0) {
    return deny("Worktree write tools require an absolute Path argument.");
  }

  const normalized = candidate;
  const segments = normalized.split("/");
  if (
    !path.isAbsolute(normalized) ||
    normalized.includes("\\") ||
    hasControlCharacters(normalized) ||
    segments.slice(1).some((segment) => !segment || segment === "." || segment === "..") ||
    SENSITIVE_PATH.test(normalized) ||
    WORKTREE_PROTECTED_PATH.test(normalized)
  ) {
    return deny("Worktree write paths must be absolute, normalized, traversal-free, and non-sensitive.");
  }

  const lexicalCandidate = path.resolve(normalized);
  const canonicalCandidate = canonicalPath(lexicalCandidate);
  if (canonicalCandidate !== lexicalCandidate) {
    return deny("Symlink traversal is not permitted for Worktree writes.");
  }

  const canonicalForPolicy = canonicalCandidate.replaceAll("\\", "/");
  if (
    SENSITIVE_PATH.test(canonicalForPolicy) ||
    WORKTREE_PROTECTED_PATH.test(canonicalForPolicy)
  ) {
    return deny("Writes to Git metadata, agent configuration, secrets, and signing material are blocked.");
  }

  const targetWorktreeRoot = getRegisteredWorktreeRoot(canonicalCandidate);
  if (
    targetWorktreeRoot !== worktreeRoot ||
    !isWithin(canonicalCandidate, [worktreeRoot])
  ) {
    return deny("Write targets must remain inside the exact active registered Git Worktree.");
  }

  const relative = path.relative(worktreeRoot, canonicalCandidate);
  if (!relative || relative === "." || relative.split(path.sep).includes("..")) {
    return deny("A Worktree write must target a file below the Worktree root.");
  }

  const taskPolicy = getTaskWritePolicy(worktreeRoot, taskWriteAllowlists);
  if (!taskPolicy) {
    return deny("No valid maintainer-owned task write allowlist is registered for this Worktree.");
  }
  if (taskPolicy.files.length === 0) {
    return deny("The active task has an empty write allowlist; all file writes are denied.");
  }

  const relativePosix = relative.split(path.sep).join("/");
  if (!taskPolicy.files.includes(relativePosix)) {
    return deny("Write target '" + relativePosix + "' is not explicitly allowlisted for task " + taskPolicy.taskId + ".");
  }

  const parentPath = path.dirname(canonicalCandidate);
  if (canonicalPath(parentPath) !== parentPath) {
    return deny("Symlink traversal in the target parent path is not permitted.");
  }
  try {
    if (!fs.statSync(parentPath).isDirectory()) {
      return deny("The parent path for a Worktree write must be an existing directory.");
    }
  } catch {
    return deny("The parent directory for a Worktree write must already exist.");
  }

  try {
    const targetStat = fs.lstatSync(canonicalCandidate);
    if (!targetStat.isFile() || targetStat.isSymbolicLink() || targetStat.nlink > 1) {
      return deny("Worktree write targets must be regular files without symlink or hard-link aliases.");
    }
  } catch (error) {
    if (error?.code !== "ENOENT") {
      return deny("The Worktree write target could not be safely inspected.");
    }
  }

  return allow();
}

function validatePath(candidate, cwd, roots) {
  if (typeof candidate !== "string" || candidate.length === 0) {
    return deny("A non-empty path is required.");
  }

  const normalized = candidate.replaceAll("\\", "/");
  if (
    normalized === "-" ||
    normalized.startsWith("-") ||
    normalized.includes("\0") ||
    SENSITIVE_PATH.test(normalized)
  ) {
    return deny("This path is not permitted.");
  }

  const resolved = path.isAbsolute(candidate)
    ? candidate
    : path.resolve(cwd, candidate);

  if (!isWithin(resolved, roots)) {
    return deny("Path arguments must remain inside the active workspace.");
  }

  if (SENSITIVE_PATH.test(canonicalPath(resolved).replaceAll("\\", "/"))) {
    return deny("Access to secret, signing, Git metadata, and environment files is blocked.");
  }

  return null;
}

function validateExistingPath(candidate, cwd, roots, expectedType = "any") {
  const pathDecision = validatePath(candidate, cwd, roots);
  if (pathDecision) return pathDecision;

  const resolved = path.isAbsolute(candidate)
    ? candidate
    : path.resolve(cwd, candidate);

  try {
    const stat = fs.statSync(canonicalPath(resolved));
    if (expectedType === "file" && !stat.isFile()) {
      return deny("This command accepts regular files only.");
    }
    if (expectedType === "directory" && !stat.isDirectory()) {
      return deny("This command requires a directory path.");
    }
  } catch {
    return deny("The requested path must exist inside the active workspace.");
  }

  return null;
}

function validatePathList(paths, cwd, roots, expectedType = "any") {
  if (paths.length === 0) return deny("At least one workspace path is required.");
  for (const candidate of paths) {
    const decision = validateExistingPath(candidate, cwd, roots, expectedType);
    if (decision) return decision;
  }
  return allow();
}

function evaluateReadPathTool(toolName, payload) {
  const field = READ_PATH_FIELDS[toolName];
  if (!field) return null;

  const args = payload?.toolCall?.args ?? {};
  const candidate = args[field];
  const roots = getWorkspaceRoots(payload);

  if (
    typeof candidate !== "string" ||
    !path.isAbsolute(candidate) ||
    roots.length === 0
  ) {
    return deny("File inspection requires an absolute path inside the active workspace.");
  }

  return validatePath(candidate, roots[0], roots);
}

function evaluateSimpleRead(executable, args, cwd, roots) {
  if (executable === "pwd") {
    return args.length === 0 ? allow() : deny("pwd does not accept arguments.");
  }

  const flags = {
    ls: new Set([
      "-l", "-a", "-la", "-al", "-1",
      "--all", "--almost-all", "--directory", "--classify", "--color=never"
    ]),
    stat: new Set(),
    file: new Set(["-b", "--brief", "--mime-type", "--mime-encoding"]),
    sha256sum: new Set(),
    cat: new Set([
      "-n", "--number", "-b", "--number-nonblank",
      "-s", "--squeeze-blank", "-T", "--show-tabs", "-A", "--show-all"
    ]),
    head: new Set(["-q", "--quiet", "-v", "--verbose"]),
    tail: new Set(["-q", "--quiet", "-v", "--verbose"])
  };

  const valueFlags = {
    head: new Set(["-n", "--lines", "-c", "--bytes"]),
    tail: new Set(["-n", "--lines", "-c", "--bytes"])
  };

  const paths = [];
  const allowedFlags = flags[executable];
  const withValue = valueFlags[executable] ?? new Set();
  let index = 0;

  while (index < args.length) {
    const token = args[index];

    if (token === "--") {
      paths.push(...args.slice(index + 1));
      break;
    }

    if (token.startsWith("-")) {
      if (withValue.has(token)) {
        const value = args[index + 1] ?? "";
        if (!/^[1-9][0-9]{0,6}$/.test(value) || Number(value) > 1000000) {
          return deny("Numeric read-command options must be bounded positive integers.");
        }
        index += 2;
        continue;
      }
      if (!allowedFlags.has(token)) {
        return deny("Option '" + token + "' is not allowed for " + executable + ".");
      }
      index += 1;
      continue;
    }

    paths.push(token);
    index += 1;
  }

  if (executable === "ls" && paths.length === 0) return allow();
  return validatePathList(
    paths,
    cwd,
    roots,
    ["cat", "head", "tail", "file", "sha256sum"].includes(executable) ? "file" : "any"
  );
}

function evaluateRg(args, cwd, roots) {
  const flags = new Set([
    "-n", "--line-number", "-i", "--ignore-case", "-F", "--fixed-strings",
    "-S", "--smart-case", "-l", "--files-with-matches", "-c", "--count",
    "--no-heading", "--no-messages", "--color=never", "--files"
  ]);

  let pattern = null;
  let listFiles = false;
  let afterSeparator = false;
  const paths = [];

  for (const token of args) {
    if (!afterSeparator && token === "--") {
      afterSeparator = true;
      continue;
    }
    if (!afterSeparator && token.startsWith("-")) {
      if (!flags.has(token)) return deny("ripgrep option '" + token + "' is not allowlisted.");
      if (token === "--files") {
        if (pattern !== null) return deny("rg --files cannot be combined with a search pattern.");
        listFiles = true;
      }
      continue;
    }
    if (listFiles) paths.push(token);
    else if (pattern === null) pattern = token;
    else paths.push(token);
  }

  if (!listFiles && (pattern === null || pattern.length === 0)) {
    return deny("rg requires a literal search pattern.");
  }
  if (listFiles && pattern !== null) {
    return deny("rg --files cannot be combined with a search pattern.");
  }
  return validatePathList(paths, cwd, roots, listFiles ? "any" : "file");
}

function evaluateGrep(args, cwd, roots) {
  const flags = new Set([
    "-n", "--line-number", "-i", "--ignore-case", "-F", "--fixed-strings",
    "-H", "--with-filename", "-h", "--no-filename",
    "-l", "--files-with-matches", "-c", "--count"
  ]);

  let pattern = null;
  let afterSeparator = false;
  const paths = [];

  for (const token of args) {
    if (!afterSeparator && token === "--") {
      afterSeparator = true;
      continue;
    }
    if (!afterSeparator && token.startsWith("-")) {
      if (!flags.has(token)) return deny("grep option '" + token + "' is not allowlisted.");
      continue;
    }
    if (pattern === null) pattern = token;
    else paths.push(token);
  }

  if (pattern === null || pattern.length === 0) {
    return deny("grep requires a literal search pattern.");
  }
  return validatePathList(paths, cwd, roots, "file");
}

function evaluateSed(args, cwd, roots) {
  let quiet = false;
  let script = null;
  let afterSeparator = false;
  const files = [];

  for (let index = 0; index < args.length; index += 1) {
    const token = args[index];

    if (!afterSeparator && token === "--") {
      afterSeparator = true;
      continue;
    }
    if (!afterSeparator && (token === "-n" || token === "--quiet" || token === "--silent")) {
      quiet = true;
      continue;
    }
    if (!afterSeparator && token === "-e") {
      if (script !== null || index + 1 >= args.length) {
        return deny("sed accepts exactly one inline print-only expression.");
      }
      script = args[index + 1];
      index += 1;
      continue;
    }
    if (!afterSeparator && token.startsWith("-")) {
      return deny("sed option '" + token + "' is not allowed.");
    }
    if (script === null) script = token;
    else files.push(token);
  }

  if (!quiet || script === null || !/^(?:[0-9]+|\$)(?:,(?:[0-9]+|\$))?p$/.test(script)) {
    return deny("sed is limited to -n with a single numeric print-only expression; w/e and in-place commands are blocked.");
  }
  return validatePathList(files, cwd, roots, "file");
}

function evaluateFind(args, cwd, roots) {
  if (args.length === 0 || args[0].startsWith("-")) {
    return deny("find requires an explicit workspace start path.");
  }

  const startDecision = validateExistingPath(args[0], cwd, roots);
  if (startDecision) return startDecision;

  for (let index = 1; index < args.length; index += 1) {
    const token = args[index];

    if (token === "-print" || token === "-print0" || token === "-prune") continue;

    if (token === "-maxdepth" || token === "-mindepth") {
      const value = args[index + 1] ?? "";
      if (!/^(0|[1-9][0-9]?)$/.test(value) || Number(value) > 12) {
        return deny("find depth must be an integer between 0 and 12.");
      }
      index += 1;
      continue;
    }

    if (token === "-type") {
      const value = args[index + 1] ?? "";
      if (!["f", "d", "l"].includes(value)) return deny("find -type is limited to f, d, or l.");
      index += 1;
      continue;
    }

    if (token === "-name" || token === "-iname") {
      const value = args[index + 1] ?? "";
      if (!value || value.startsWith("-") || value.includes("/") || value.includes("\\")) {
        return deny("find name predicates must be simple filename literals.");
      }
      index += 1;
      continue;
    }

    return deny("find expression '" + token + "' is not allowlisted.");
  }

  return allow();
}

function evaluateJq(args, cwd, roots) {
  const flags = new Set([
    "-r", "--raw-output", "-c", "--compact-output",
    "-e", "--exit-status", "-M", "--monochrome-output"
  ]);

  let filter = null;
  let afterSeparator = false;
  const files = [];

  for (const token of args) {
    if (!afterSeparator && token === "--") {
      afterSeparator = true;
      continue;
    }
    if (!afterSeparator && token.startsWith("-")) {
      if (!flags.has(token)) return deny("jq option '" + token + "' is not allowlisted.");
      continue;
    }
    if (filter === null) filter = token;
    else files.push(token);
  }

  if (
    filter === null ||
    !/^(?:\.|[A-Za-z_][A-Za-z0-9_]*|\.[A-Za-z_][A-Za-z0-9_]*(?:\.[A-Za-z_][A-Za-z0-9_]*)*)$/.test(filter)
  ) {
    return deny("jq is limited to simple property-selection filters.");
  }
  return validatePathList(files, cwd, roots, "file");
}

function isSafeRevision(token) {
  return token === "HEAD" || /^[0-9a-f]{7,40}$/i.test(token);
}

function evaluateGit(args, cwd, roots, taskWriteAllowlists) {
  const subcommand = args[0] ?? "";
  const rest = args.slice(1);

  if (
    !subcommand ||
    subcommand.startsWith("-") ||
    rest.some((token) =>
      token === "--output" || token.startsWith("--output=") ||
      token === "-o" || token.startsWith("-o=")
    )
  ) {
    return deny("Git global options and output-file redirection are not permitted.");
  }

  const separatorIndex = rest.indexOf("--");
  const beforeSeparator = separatorIndex < 0 ? rest : rest.slice(0, separatorIndex);
  const pathspecs = separatorIndex < 0 ? [] : rest.slice(separatorIndex + 1);
  const validatePathspecs = () =>
    pathspecs.length === 0 ? null : validatePathList(pathspecs, cwd, roots);

  if (subcommand === "status") {
    const allowed = new Set([
      "--short", "--branch", "--porcelain", "--porcelain=v1",
      "--untracked-files=no", "--untracked-files=normal",
      "--untracked-files=all", "--ignored=no"
    ]);
    if (beforeSeparator.some((token) => !allowed.has(token))) {
      return deny("git status accepts only explicitly allowlisted read-only flags.");
    }
    return validatePathspecs() ?? allow();
  }

  if (subcommand === "diff") {
    if (beforeSeparator.length === 2 && beforeSeparator.includes("--no-ext-diff") && beforeSeparator.includes("--no-textconv") && pathspecs.length > 0) {
      const grant = getTaskWritePolicy(roots[0], taskWriteAllowlists);
      const exact = cwd === roots[0] && grant && pathspecs.every((item) => grant.files.includes(item));
      return exact ? validatePathspecs() ?? allow() : deny("Patch output is limited to exact active task files.");
    }
    const allowed = new Set([
      "--check", "--stat", "--name-only", "--name-status",
      "--cached", "--no-ext-diff", "--no-color", "--color=never", "--no-renames"
    ]);
    if (beforeSeparator.some((token) => !allowed.has(token))) {
      return deny("git diff option is not allowlisted; patch output and --output are blocked.");
    }
    if (!beforeSeparator.some((token) =>
      ["--check", "--stat", "--name-only", "--name-status"].includes(token)
    )) {
      return deny("git diff is limited to --check, --stat, and filename-only output.");
    }
    return validatePathspecs() ?? allow();
  }

  if (subcommand === "log" || subcommand === "show") {
    const allowed = new Set([
      "--oneline", "--decorate", "--no-decorate", "--date=short", "--date=iso",
      "--stat", "--name-only", "--name-status", "--no-patch", "--no-color",
      "--format=%h", "--format=%s", "--format=%h-%s", "--pretty=oneline"
    ]);
    for (let index = 0; index < beforeSeparator.length; index += 1) {
      const token = beforeSeparator[index];
      if (token === "-n" || token === "--max-count") {
        if (!/^[1-9][0-9]?$/.test(beforeSeparator[++index] ?? "")) return deny("Git metadata count must be 1..99.");
        continue;
      }
      if (/^-n[1-9][0-9]?$/.test(token) || /^--max-count=[1-9][0-9]?$/.test(token)) continue;
      if (allowed.has(token) || /^-[1-9][0-9]?$/.test(token)) continue;
      if (!isSafeRevision(token)) {
        return deny("Git revision arguments must be HEAD or a hexadecimal commit ID.");
      }
    }
    const metadataOnly = beforeSeparator.some((token) =>
      [
        "--oneline", "--stat", "--name-only", "--name-status", "--no-patch",
        "--format=%h", "--format=%s", "--format=%h-%s", "--pretty=oneline"
      ].includes(token)
    );
    if (!metadataOnly) {
      return deny("git " + subcommand + " is limited to commit metadata; file-content output is blocked.");
    }
    return validatePathspecs() ?? allow();
  }

  if (subcommand === "rev-parse") {
    const allowed = new Set([
      "--show-toplevel", "--show-prefix", "--is-inside-work-tree", "--verify"
    ]);
    if (beforeSeparator.some((token) => !allowed.has(token) && !isSafeRevision(token))) {
      return deny("git rev-parse accepts only repository metadata and HEAD/object IDs.");
    }
    return allow();
  }

  if (subcommand === "ls-files") {
    const allowed = new Set([
      "--cached", "--others", "--exclude-standard",
      "--stage", "--full-name", "--error-unmatch"
    ]);
    if (beforeSeparator.some((token) => !allowed.has(token))) {
      return deny("git ls-files option is not allowlisted.");
    }
    return validatePathspecs() ?? allow();
  }

  if (subcommand === "diff-tree") {
    const allowed = new Set([
      "--no-commit-id", "--name-only", "--name-status", "-r", "--root", "--no-renames"
    ]);
    if (beforeSeparator.some((token) => !allowed.has(token) && !isSafeRevision(token))) {
      return deny("git diff-tree accepts only filename metadata and safe commit IDs.");
    }
    if (!beforeSeparator.some((token) => ["--name-only", "--name-status"].includes(token))) {
      return deny("git diff-tree must use filename-only output.");
    }
    return validatePathspecs() ?? allow();
  }

  if (subcommand === "cat-file") {
    if (
      beforeSeparator.length !== 2 ||
      !["-t", "-s"].includes(beforeSeparator[0]) ||
      !isSafeRevision(beforeSeparator[1])
    ) {
      return deny("git cat-file is limited to object type/size metadata; object contents are blocked.");
    }
    return allow();
  }

  if (subcommand === "branch") {
    return rest.length === 1 && ["--show-current", "-vv"].includes(rest[0])
      ? allow()
      : deny("Only git branch --show-current and git branch -vv are permitted.");
  }

  return deny("Git operation '" + subcommand + "' is not on the read-only allowlist.");
}

function evaluateAgy(tokens, cwd, roots) {
  if (tokens.length === 2 && ["--version", "--help"].includes(tokens[1])) return allow();
  if (tokens.length === 2 && ["agents", "models"].includes(tokens[1])) return allow();
  if (tokens.length === 3 && tokens[1] === "plugin" && tokens[2] === "list") return allow();

  if (tokens[1] === "plugin" && tokens[2] === "validate") {
    const paths = [];
    for (const token of tokens.slice(3)) {
      if (token === "--strict") continue;
      if (token.startsWith("-")) return deny("agy plugin validate option is not allowlisted.");
      paths.push(token);
    }
    if (paths.length !== 1) return deny("agy plugin validate requires exactly one plugin path.");
    const decision = validateExistingPath(paths[0], cwd, roots, "directory");
    if (decision) return decision;
    return allow();
  }

  return deny("Agent commands may inspect the CLI but may not alter plugin or agent configuration.");
}

function evaluateGodot(tokens, roots) {
  if (tokens.length === 2 && ["--version", "--help"].includes(tokens[1])) return allow();
  let headless = false;
  let projectPath = null;
  let script = null;

  for (let index = 1; index < tokens.length; index += 1) {
    const token = tokens[index];

    if (token === "--headless" || token === "--quit") {
      if (token === "--headless") headless = true;
      continue;
    }

    if (token === "--path" || token === "--script") {
      const value = tokens[index + 1] ?? "";
      if (!value || value.startsWith("-")) return deny("Godot option requires a valid value.");
      if (token === "--path") projectPath = value;
      else script = value;
      index += 1;
      continue;
    }

    return deny("Godot option '" + token + "' is not allowlisted.");
  }

  if (!headless || projectPath !== "." || !script || !script.startsWith("res://tests/")) {
    return deny("Godot is limited to existing headless scripts under res://tests/.");
  }

  const scriptPath = path.resolve(roots[0], script.slice("res://".length));
  const testsRoot = path.resolve(roots[0], "tests");
  if (!isWithin(scriptPath, [testsRoot]) || !fs.existsSync(scriptPath)) {
    return deny("Godot test scripts must exist under the workspace tests directory.");
  }

  try {
    if (!fs.statSync(scriptPath).isFile()) return deny("Godot test target must be a regular file.");
  } catch {
    return deny("Godot test target could not be verified.");
  }

  return allow();
}

function isApprovedAgentctlExecutable(token, cwd, workspaceRoot) {
  const expected = path.resolve(workspaceRoot, "tools/device-tests/agentctl");
  const expectedRelative = "tools/device-tests/agentctl";
  if (token !== expectedRelative && token !== expected) return false;

  const actual = path.isAbsolute(token) ? path.resolve(token) : path.resolve(cwd, token);
  if (actual !== expected || canonicalPath(actual) !== expected) return false;

  try {
    const stat = fs.lstatSync(actual);
    return stat.isFile() && !stat.isSymbolicLink() && stat.nlink === 1 && (stat.mode & 0o111) !== 0;
  } catch {
    return false;
  }
}

function evaluateRunCommand(payload, taskWriteAllowlists) {
  const args = payload?.toolCall?.args ?? {};
  const command = args.CommandLine;

  if (typeof command !== "string" || command.trim().length === 0) {
    return deny("Missing CommandLine; command execution is denied.");
  }
  if (command.length > MAX_COMMAND_LENGTH) return deny("Command exceeds the policy length limit.");
  if (SHELL_META.test(command) || command.includes(String.fromCharCode(96))) {
    return deny("Shell chaining, substitution, globbing, redirection, quoting, and comments are disabled.");
  }

  const roots = getWorkspaceRoots(payload);
  if (roots.length === 0) return deny("Workspace root is missing; command cannot be constrained.");

  const cwd = args.Cwd ?? roots[0];
  if (typeof cwd !== "string" || !path.isAbsolute(cwd) || !isWithin(cwd, roots)) {
    return deny("Command working directory must remain inside the active workspace.");
  }

  const tokens = command.trim().split(/\s+/).filter(Boolean);
  if (tokens.length === 0 || tokens.length > MAX_COMMAND_TOKENS) {
    return deny("Command token count is invalid.");
  }

  const executableToken = tokens[0];
  const executable = basename(executableToken);
  if (executableToken !== executable) {
    if (
      executable !== "agentctl" ||
      !isApprovedAgentctlExecutable(executableToken, cwd, roots[0])
    ) {
      return deny("Path-qualified executables are blocked; only the exact project agentctl wrapper may be invoked by path.");
    }
  } else if (executable === "agentctl") {
    return deny("Invoke device QA only through the exact tools/device-tests/agentctl path.");
  }

  const commandArgs = tokens.slice(1);
  if (executable === "which") {
    return commandArgs.length === 1 && ["godot", "agy", "git", "node", "cc"].includes(commandArgs[0])
      ? allow() : deny("which is limited to the known project toolchain.");
  }

  // A fixed project test command is executable code, not an OS sandbox.
  if (executable === "node" && ["node --test tools/agent-guard/test-state.mjs", "node --test tools/agent-guard/test-state.mjs tools/agent-guard/test-launcher.mjs"].includes(command)) {
    const active = getActiveWorktreeRoot(payload);
    const grant = active && getTaskWritePolicy(active, taskWriteAllowlists);
    return active === cwd && grant && grant.files.length > 0
      ? allow() : deny("Guard tests require a live task grant in the exact worktree.");
  }

  const blockedExecutables = new Set([
    "adb", "appium", "phone-queue", "game-test", "phone-connect",
    "pm", "am", "input", "monkey", "logcat", "settings", "supervisorctl",
    "rish", "shizuku", "curl", "wget", "nc", "ncat", "socat", "ssh", "scp",
    "sftp", "rsync", "sudo", "su", "rm", "rmdir", "unlink", "mv", "cp",
    "chmod", "chown", "kill", "pkill", "killall", "mount", "umount",
    "mkfs", "fdisk", "parted", "dd", "apt", "apt-get", "dpkg", "pip",
    "pip3", "npm", "npx", "node", "python", "python3", "perl", "ruby",
    "php", "lua", "busybox", "env", "eval", "sh", "dash", "zsh", "fish"
  ]);
  if (blockedExecutables.has(executable)) {
    return deny("Direct execution of '" + executable + "' is blocked.");
  }

  if (executable === "bash") {
    const expected = "tools/device-tests/test-wrapper.sh";
    const actual = commandArgs[0] ?? "";
    return commandArgs.length === 1 &&
      actual === expected &&
      isWithin(path.resolve(cwd, actual), roots) &&
      fs.existsSync(path.resolve(cwd, actual))
      ? allow()
      : deny("Only the fixed device-wrapper unit-test script may run through Bash.");
  }

  if (executable === "agentctl") {
    const expected = path.resolve(roots[0], "tools/device-tests/agentctl");
    const actual = path.resolve(cwd, tokens[0]);
    const actions = new Set(["status", "resources", "battery", "thermal", "performance-check", "screenshot", "logcat", "inspect-installed"]);
    const readOnlyDeviceAction = commandArgs.length === 1 &&
      (actions.has(commandArgs[0]) || commandArgs[0] === "--help" || commandArgs[0] === "help");
    const classicPlan = commandArgs.length === 2 && commandArgs[0] === "classic-plan" &&
      /^(?:[0-9]{1,4}|x)(?:_(?:[0-9]{1,4}|x)){1,11}$/.test(commandArgs[1]);
    const fetchBuild = commandArgs.length === 5 && commandArgs[0] === "fetch-build" &&
      commandArgs[1] === "--run-id" && /^[1-9][0-9]{0,19}$/.test(commandArgs[2]) &&
      commandArgs[3] === "--commit" && /^[0-9a-f]{40}$/.test(commandArgs[4]);
    const active = getActiveWorktreeRoot(payload);
    const grant = active && getTaskWritePolicy(active, taskWriteAllowlists);
    const capture = commandArgs.length === 1 && commandArgs[0] === "capture-restore" &&
      active === cwd && grant && grant.deviceCapture &&
      /^[1-9][0-9]{0,19}$/.test(grant.deviceCapture.runId) &&
      /^[0-9a-f]{40}$/.test(grant.deviceCapture.commit) &&
      /^[0-9a-f]{64}$/.test(grant.deviceCapture.apkSha256);
    const playGrant = grant && grant.devicePlay &&
      /^[1-9][0-9]{0,19}$/.test(grant.devicePlay.runId) &&
      /^[0-9a-f]{40}$/.test(grant.devicePlay.commit) &&
      /^[0-9a-f]{64}$/.test(grant.devicePlay.apkSha256);
    const delegationCheck = active === cwd && grant && commandArgs.length >= 5 && commandArgs.length <= 53 &&
      commandArgs[0] === "delegation-check" &&
      /^[A-Z0-9][A-Z0-9-]{2,63}$/.test(commandArgs[1]) && commandArgs[1] !== grant.taskId &&
      /^[a-z][a-z0-9-]{1,63}$/.test(commandArgs[2]) &&
      /^[1-9][0-9]{0,3}$/.test(commandArgs[3]) && Number(commandArgs[3]) >= 5 && Number(commandArgs[3]) <= 1800 &&
      (commandArgs[4] === "read" || (commandArgs[4] === "play" && playGrant)) &&
      new Set(commandArgs.slice(5)).size === commandArgs.slice(5).length &&
      commandArgs.slice(5).every(file => isSafeTaskRelativeFile(file) && grant.files.includes(file));
    // Scope mutations happen only in the hook, where the native actor is known.
    const scopeBind = active === cwd && grant && commandArgs[0] === "child-scope" && commandArgs[1] === "bind" &&
      commandArgs.length >= 4 && commandArgs.length <= 52 && nativeId(commandArgs[2]) &&
      /^[1-9][0-9]{0,3}$/.test(commandArgs[3]) && Number(commandArgs[3]) >= 5 && Number(commandArgs[3]) <= 1800 &&
      new Set(commandArgs.slice(4)).size === commandArgs.slice(4).length &&
      commandArgs.slice(4).every(file => isSafeTaskRelativeFile(file) && grant.files.includes(file));
    const scopeRevoke = active === cwd && grant && commandArgs.length === 3 && commandArgs[0] === "child-scope" &&
      commandArgs[1] === "revoke" && nativeId(commandArgs[2]);
    if (actual === expected && (scopeBind || scopeRevoke)) {
      const data={...payload,targetId:commandArgs[2],seconds:Number(commandArgs[3]),files:commandArgs.slice(4)};
      const decision=admissionControl(process.env.LS_AGENT_ADMISSION_DIR,process.env.LS_POLICY_SNAPSHOT,
        grant,scopeBind ? "bindChild" : "revokeChild",data,payload.conversationId);
      if (decision.decision !== "allow") return decision;
    }
    // Bounded scheduling advice also saves a private advisory checkpoint.
    const scheduleAdvice = active === cwd && grant && commandArgs[0] === "schedule" &&
      ((commandArgs.length === 3 && commandArgs[1] === "--request" && /^[A-Za-z0-9_-]{1,1400}$/.test(commandArgs[2])) || (
      commandArgs.length >= 2 && commandArgs.length <= 60 &&
      commandArgs.slice(1).join(" ").length <= 1400 &&
      commandArgs.slice(1).every(token => /^[A-Za-z0-9_./-]{1,240}$/.test(token) && !token.startsWith("-"))));
    // Preserve only bounded scheduler context; checkpoint inspection never resumes work.
    const checkpoint = active === cwd && grant && commandArgs[0] === "checkpoint" &&
      (/^[A-Za-z0-9][A-Za-z0-9_-]{0,63}$/.test(commandArgs[2] || "") || (commandArgs[1] === "reconcile" && commandArgs[2] === "--automatic")) && (
        (commandArgs[1] === "automatic" && commandArgs[2] === "status" && commandArgs.length === 3) ||
        (commandArgs[1] === "inspect" && commandArgs.length === 3) ||
        (commandArgs[1] === "reconcile" && commandArgs.length >= 4 && commandArgs.length <= 62 &&
          ["--done", "--retry", "--blocked"].includes(commandArgs[3]) &&
          commandArgs.slice(3).join(" ").length <= 1400 &&
          commandArgs.slice(3).every(token => ["--done", "--retry", "--blocked"].includes(token) || /^[A-Za-z0-9][A-Za-z0-9_-]{0,63}$/.test(token))) ||
        (commandArgs[1] === "save" && commandArgs.length >= 4 && commandArgs.length <= 62 &&
          commandArgs.slice(3).join(" ").length <= 1400 &&
          commandArgs.slice(3).every(token => /^[A-Za-z0-9_./-]{1,240}$/.test(token) && !token.startsWith("-"))));
    const learning = active === cwd && grant && commandArgs[0] === "learn" && (
      (commandArgs[1] === "recent" && (commandArgs.length === 2 ||
       (commandArgs.length === 3 && ["agents", "game", "device", "tooling"].includes(commandArgs[2])))) ||
      (commandArgs.length === 3 && commandArgs[1] === "evidence" && /^[A-Z][A-Z0-9-]{2,63}$/.test(commandArgs[2])) ||
      (commandArgs.length === 7 && commandArgs[1] === "record" &&
       /^[A-Z][A-Z0-9-]{2,63}$/.test(commandArgs[2]) &&
       ["agents", "game", "device", "tooling"].includes(commandArgs[3]) &&
       ["PASS", "FAIL", "UNKNOWN"].includes(commandArgs[4]) &&
       isSafeTaskRelativeFile(commandArgs[5]) && /^[A-Za-z0-9_-]{1,120}$/.test(commandArgs[6])));
    const capabilities = active === cwd && grant && commandArgs.length === 2 && commandArgs[0] === "capabilities" && commandArgs[1] === "status";
    const capacityControl = active === cwd && grant && commandArgs[0] === "capacity" && (
      (commandArgs.length === 2 && commandArgs[1] === "status") ||
      (commandArgs.length === 3 && commandArgs[1] === "set" && /^(?:[1-9]|1[0-6])$/.test(commandArgs[2])));
    if (actual === expected && capacityControl && commandArgs[1] === "set") {
      const decision=admissionControl(process.env.LS_AGENT_ADMISSION_DIR, process.env.LS_POLICY_SNAPSHOT,
                                      grant, "set", Number(commandArgs[2]), payload.conversationId);
      if (decision.decision !== "allow") return decision;
    }
    const play = active === cwd && playGrant && (
      (commandArgs.length === 1 && ["game-open", "game-capture", "game-finish"].includes(commandArgs[0])) ||
      (commandArgs.length === 6 && commandArgs[0] === "game-classic" &&
       /^(?:[0-9]{1,4}|x)(?:_(?:[0-9]{1,4}|x)){1,11}$/.test(commandArgs[1]) &&
       /^[0-9]{1,3}(?:_[0-9]{1,3}){1,11}$/.test(commandArgs[2]) &&
       /^[0-9]{1,4}(?:_[0-9]{1,4}){3}$/.test(commandArgs[3]) &&
       /^(?:0|[1-9]|[12][0-9]|3[0-2])$/.test(commandArgs[4]) && /^[1-5]$/.test(commandArgs[5])) ||
      (commandArgs.length === 5 && commandArgs[0] === "game-move" &&
       [commandArgs[1], commandArgs[3]].every(x => /^(0|[1-9][0-9]{0,2})$/.test(x) && Number(x) < 720) &&
       [commandArgs[2], commandArgs[4]].every(y => /^(0|[1-9][0-9]{0,3})$/.test(y) && Number(y) < 1600)) ||
      (commandArgs.length === 3 && commandArgs[0] === "game-tap" &&
       /^(0|[1-9][0-9]{0,2})$/.test(commandArgs[1]) && Number(commandArgs[1]) < 720 &&
       /^(0|[1-9][0-9]{0,3})$/.test(commandArgs[2]) && Number(commandArgs[2]) < 1600));
    return actual === expected && (readOnlyDeviceAction || classicPlan || fetchBuild || capture || play || delegationCheck || scopeBind || scopeRevoke || scheduleAdvice || checkpoint || learning || capacityControl || capabilities)
      ? allow()
      : deny("Only scoped device operations through agentctl are allowed.");
  }

  if (executable === "device_qa.py") {
    return deny("Call the package-scoped tools/device-tests/agentctl wrapper, not its implementation.");
  }

  if (executable === "godot") return evaluateGodot(tokens, roots);
  if (executable === "git") return evaluateGit(commandArgs, cwd, roots, taskWriteAllowlists);
  if (executable === "agy") return evaluateAgy(tokens, cwd, roots);
  if (executable === "rg") return evaluateRg(commandArgs, cwd, roots);
  if (executable === "grep") return evaluateGrep(commandArgs, cwd, roots);
  if (executable === "sed") return evaluateSed(commandArgs, cwd, roots);
  if (executable === "find") return evaluateFind(commandArgs, cwd, roots);
  if (executable === "jq") return evaluateJq(commandArgs, cwd, roots);

  if (["pwd", "ls", "stat", "file", "sha256sum", "cat", "head", "tail"].includes(executable)) {
    return evaluateSimpleRead(executable, commandArgs, cwd, roots);
  }

  return deny("Command '" + executable + "' is not on the project command allowlist.");
}

function monitoredCapacity(filename) {
  let fd;
  try {
    if (typeof filename !== "string" || !path.isAbsolute(filename)) return null;
    fd=fs.openSync(filename,fs.constants.O_RDONLY | fs.constants.O_NOFOLLOW);
    const stat=fs.fstatSync(fd);
    if (!stat.isFile() || stat.uid !== process.getuid() || (stat.mode & 0o077) !== 0 || stat.size > 65536) return null;
    const sample=JSON.parse(fs.readFileSync(fd,"utf8")), age=Date.now()/1000-sample.captured_at;
    const cap=sample?.advice?.recommendation?.parallel_tasks_including_main;
    if (sample.version !== 1 || !Number.isFinite(age) || age < -5 || age > 45 || !Number.isInteger(cap) || cap < 1 || cap > 16) return null;
    return cap;
  } catch { return null; }
  finally { if (fd !== undefined) { try { fs.closeSync(fd); } catch {} } }
}

// The transcript path comes from the native hook, never from an agent command.
// Keep failed, partial, changed, unsafe, or unfamiliar evidence reserved.
const nativeId = value => typeof value === "string" && /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/.test(value);
function nativeEvent(value, actor) {
  return value && value.conversationId === actor && nativeId(actor) &&
    Number.isSafeInteger(value.stepIdx) && value.stepIdx > 0 &&
    typeof value.toolCall?.id === "string" && /^call_[0-9]+$/.test(value.toolCall.id) &&
    value.transcriptPath === path.join(os.homedir(), ".gemini/antigravity-cli/brain", actor, ".system_generated/logs/transcript_full.jsonl");
}
function nativeTranscript(filename, actor) {
  let fd;
  try {
    const base=path.join(os.homedir(), ".gemini/antigravity-cli/brain", actor);
    if (!nativeId(actor) || filename !== path.join(base, ".system_generated/logs/transcript_full.jsonl") ||
        fs.realpathSync(filename) !== filename) return null;
    for (const dir of [path.join(os.homedir(),".gemini"),path.join(os.homedir(),".gemini/antigravity-cli"),path.join(os.homedir(),".gemini/antigravity-cli/brain"),base,path.join(base,".system_generated"),path.join(base,".system_generated/logs")]) {
      const stat=fs.lstatSync(dir);
      if (!stat.isDirectory() || stat.isSymbolicLink() || stat.uid !== process.getuid() || (stat.mode & 0o022)) return null;
    }
    fd=fs.openSync(filename,fs.constants.O_RDONLY | fs.constants.O_NOFOLLOW);
    const before=fs.fstatSync(fd,{bigint:true});
    if (!before.isFile() || before.uid !== BigInt(process.getuid()) || (before.mode & 0o077n) || before.nlink !== 1n || before.size > 8n*1024n*1024n) return null;
    const text=fs.readFileSync(fd,"utf8"), after=fs.fstatSync(fd,{bigint:true});
    if (before.dev!==after.dev || before.ino!==after.ino || before.size!==after.size || before.mtimeNs!==after.mtimeNs || before.ctimeNs!==after.ctimeNs || !text.endsWith("\n")) return null;
    return text.trimEnd().split("\n").map(line=>JSON.parse(line));
  } catch { return null; }
  finally { if (fd !== undefined) fs.closeSync(fd); }
}
function reconcileReaps(state) {
  if (!Array.isArray(state.reservations)) return false;
  let changed=false;
  for (const reservation of state.reservations) {
    const close=reservation.closing;
    if (!close?.post || reservation.reaped || reservation.parent !== state.owner ||
        state.reservations.some(other => other !== reservation && other.parent === close.child)) continue;
    const records=nativeTranscript(reservation.transcriptPath,state.owner);
    if (!records || resolveInvocation(records,reservation.step) !== close.child ||
        !verifyKill(records,close.step,[close.child])) continue;
    reservation.reaped=true; state.used--; changed=true;
  }
  return changed;
}

// Only a matched native kill can recycle a direct leaf reservation.
export function admissionControl(dir, snapshot, grant, action, value, actor) {
  let lock = null, locked = false, stateFd = null;
  try {
    if (typeof dir !== "string" || typeof snapshot !== "string" || !path.isAbsolute(dir) || !path.isAbsolute(snapshot) ||
        !grant || typeof grant.sessionId !== "string" || !Number.isFinite(Date.parse(grant.expiresAt)) ||
        Date.parse(grant.expiresAt) <= Date.now() || fs.existsSync(path.join(snapshot, "REVOKED")))
      throw Error("No active admission grant");
    const d = fs.lstatSync(dir);
    if (!d.isDirectory() || d.isSymbolicLink() || d.uid !== process.getuid() || (d.mode & 0o777) !== 0o700 || fs.realpathSync(dir) !== dir)
      throw Error("Admission directory is not private");
    lock = path.join(dir, "lock");
    let acquired = false;
    for (let n=0; n<100; n++) {
      try { fs.mkdirSync(lock, {mode:0o700}); acquired=true; break; }
      catch (error) { if (error.code !== "EEXIST") throw error; Atomics.wait(new Int32Array(new SharedArrayBuffer(4)),0,0,10); }
    }
    if (!acquired) { lock = null; throw Error("Admission lock busy"); }
    locked = true;
    const statePath=path.join(dir,"state.json");
    stateFd=fs.openSync(statePath, fs.constants.O_RDWR | fs.constants.O_NOFOLLOW);
    const st=fs.fstatSync(stateFd);
    if (!st.isFile() || st.isSymbolicLink() || st.uid !== process.getuid() || (st.mode & 0o777) !== 0o600 || st.nlink !== 1 || st.size > 65536)
      throw Error("Admission state is not private");
    const state=JSON.parse(fs.readFileSync(stateFd,"utf8"));
    if (state.snapshot !== snapshot || state.sessionId !== grant.sessionId || state.expiresAt !== grant.expiresAt ||
        !Number.isInteger(state.capacity) || state.capacity < 1 || state.capacity > 16 ||
        !Number.isInteger(state.used) || state.used < 0 || state.used >= state.capacity)
      throw Error("Invalid admission state");
    if (state.reservations !== undefined && (!Array.isArray(state.reservations) || state.reservations.length > 512 ||
        state.reservations.some(r=>!r || !nativeId(r.parent) || (r.reaped !== undefined && r.reaped !== true)) ||
        state.reservations.filter(r=>!r.reaped).length > state.used)) throw Error("Invalid reservation state");
    for (const r of state.reservations ?? []) {
      if (r.scope === undefined) continue;
      const c=r.scope;
      if (!c || !nativeId(c.child) || typeof c.revoked !== "boolean" || !Number.isFinite(Date.parse(c.expiresAt)) ||
          Date.parse(c.expiresAt) > Date.parse(grant.expiresAt) || !Array.isArray(c.files) || !Array.isArray(grant.files) ||
          c.files.length > 48 || new Set(c.files).size !== c.files.length ||
          c.files.some(f => !isSafeTaskRelativeFile(f) || !grant.files.includes(f))) throw Error("Invalid child scope state");
    }
    if (["admit", "set"].includes(action)) {
      if (typeof actor !== "string" || !/^[0-9a-f]{8}-[0-9a-f-]{27}$/i.test(actor)) throw Error("Missing trusted conversation identity");
      if (state.owner === undefined || state.owner === null) state.owner = actor;
      if (typeof state.owner !== "string" || !/^[0-9a-f]{8}-[0-9a-f-]{27}$/i.test(state.owner)) throw Error("Invalid admission owner");
      if (action === "set" && actor !== state.owner) throw Error("Only the lead conversation may change capacity");
    }
    let changed = reconcileReaps(state);
    const observed=monitoredCapacity(process.env.LS_RESOURCE_SNAPSHOT);
    const effective=observed === null ? state.capacity : Math.min(state.capacity, observed);
    if (action === "admit") {
      if (Array.isArray(state.reservations) && state.reservations.some(r => r.closing?.child === actor || r.scope?.child === actor))
        throw Error("Closing or scoped child cannot invoke another subagent");
      if (state.used >= effective - 1) throw Error("Session subagent capacity exhausted; reservations expire when session ends");
      state.used++;
      if (!Array.isArray(state.reservations)) state.reservations=[];
      const reservation = nativeEvent(value,actor) ? {parent:actor,step:value.stepIdx,toolId:value.toolCall.id,transcriptPath:value.transcriptPath} : {parent:actor};
      if (reservation.step !== undefined && state.reservations.some(r=>r.parent===actor && (r.step===reservation.step || r.toolId===reservation.toolId)))
        throw Error("Duplicate native invocation reservation");
      state.reservations.push(reservation); changed=true;
    } else if (action === "preKill") {
      if (actor !== state.owner || !nativeEvent(value,actor) || !Array.isArray(value.targetIds) || value.targetIds.length!==1 || !nativeId(value.targetIds[0]))
        throw Error("Kill cannot be tracked safely");
      const records=nativeTranscript(value.transcriptPath,actor), target=value.targetIds[0];
      if (!records || !Array.isArray(state.reservations)) throw Error("Invocation evidence unavailable");
      const found=state.reservations.filter(r=>!r.reaped && !r.closing && r.parent===actor && r.transcriptPath===value.transcriptPath && resolveInvocation(records,r.step)===target);
      if (found.length!==1 || state.reservations.some(r=>r.parent===target)) throw Error("Target is not a uniquely identified direct leaf");
      found[0].closing={child:target,step:value.stepIdx,toolId:value.toolCall.id,post:false}; changed=true;
    } else if (action === "postKill") {
      if (actor !== state.owner || !nativeEvent(value,actor) || (value.error !== undefined && value.error !== null && value.error !== "") ||
          !Array.isArray(value.targetIds) || value.targetIds.length!==1 || !nativeId(value.targetIds[0]) || !Array.isArray(state.reservations))
        throw Error("Kill completion cannot be tracked safely");
      const found=state.reservations.filter(r=>r.parent===actor && !r.reaped && r.closing && !r.closing.post && r.closing.child===value.targetIds[0] &&
        r.closing.step===value.stepIdx && r.closing.toolId===value.toolCall.id && r.transcriptPath===value.transcriptPath);
      if(found.length!==1) throw Error("Kill completion does not match a pending close");
      found[0].closing.post=true; changed=true;
    } else if (action === "bindChild" || action === "revokeChild") {
      if (actor !== state.owner || !nativeEvent(value,actor) || !nativeId(value.targetId) || !Array.isArray(state.reservations))
        throw Error("Only the lead may bind a verified direct child");
      const records=nativeTranscript(value.transcriptPath,actor);
      if (!records) throw Error("Native invocation evidence unavailable");
      const found=state.reservations.filter(r=>!r.reaped && !r.closing && r.parent===actor && r.transcriptPath===value.transcriptPath &&
        resolveInvocation(records,r.step)===value.targetId);
      if (found.length!==1 || state.reservations.some(r=>r.parent===value.targetId)) throw Error("Child identity is ambiguous or has descendants");
      const reservation=found[0];
      if (action === "bindChild") {
        const info=resolveInvocationInfo(records,reservation.step);
        const now=Date.now();
        if (reservation.scope || !Number.isSafeInteger(value.seconds) || value.seconds < 5 || value.seconds > 1800 ||
            !Array.isArray(value.files) || value.files.length > 48 || new Set(value.files).size!==value.files.length ||
            !Array.isArray(grant.files) || value.files.some(f=>!isSafeTaskRelativeFile(f) || !grant.files.includes(f)) ||
            (value.files.length && !SCOPED_WRITERS.has(info?.typeName)) || now+value.seconds*1000 > Date.parse(grant.expiresAt))
          throw Error("Invalid child scope or parent ceiling");
        reservation.scope={child:value.targetId,files:value.files,expiresAt:new Date(now+value.seconds*1000).toISOString(),revoked:false};
      } else {
        if (!reservation.scope || reservation.scope.child !== value.targetId || reservation.scope.revoked) throw Error("Child scope is absent or revoked");
        reservation.scope.revoked=true;
      }
      changed=true;
    } else if (action === "check") {
      if (!nativeEvent(value, actor)) throw Error("Missing trusted native hook identity");
      if (Array.isArray(state.reservations) && state.reservations.some(r => r.closing?.child === actor))
        throw Error("Child authorization revoked when its tracked kill began");
      const scopes=(state.reservations ?? []).filter(r=>r.scope?.child===actor);
      if (scopes.length>1) throw Error("Ambiguous child scope");
      if (scopes.length && (scopes[0].scope.revoked || Date.parse(scopes[0].scope.expiresAt) <= Date.now())) throw Error("Child scope expired or revoked");
    } else if (action === "scopeStatus") {
      if (!nativeId(value)) throw Error("Invalid child identity");
    } else if (action === "set") {
      if (!Number.isInteger(value) || value < 1 || value > 16 || value < state.used + 1)
        throw Error("Capacity must be 1..16 and include all reserved slots");
      state.capacity=value; changed=true;
    } else if (action !== "status") throw Error("Unknown capacity action");
    if (changed) {
      const bytes=Buffer.from(JSON.stringify(state)); fs.ftruncateSync(stateFd,0);
      if (fs.writeSync(stateFd,bytes,0,bytes.length,0) !== bytes.length) throw Error("Partial admission state write");
    }
    const currentEffective=observed === null ? state.capacity : Math.min(state.capacity, observed);
    return {decision:"allow", capacity:state.capacity, effective_capacity:currentEffective, used:state.used,
            remaining:Math.max(0,currentEffective-1-state.used), resource_source:observed === null ? "configured" : "session_monitor",
            ...(action === "check" ? {childScope:(state.reservations ?? []).find(r=>r.scope?.child===actor)?.scope ?? null} : {}),
            ...(action === "scopeStatus" ? {childScope:(state.reservations ?? []).find(r=>r.scope?.child===value)?.scope ?? null} : {}),
            note:"reservations release only after verified native direct-leaf kill"};
  } catch (error) { return deny(error.message || "Admission unavailable"); }
  finally { if (stateFd !== null) { try { fs.closeSync(stateFd); } catch {} }
    if (locked && lock) { try { fs.rmdirSync(lock); } catch {} } }
}

export function evaluate(payload, taskWriteAllowlists = WORKTREE_TASK_WRITE_ALLOWLISTS) {
  const toolName = payload?.toolCall?.name;

  if (typeof toolName !== "string" || toolName.length === 0) {
    return deny("Missing tool name; request denied closed.");
  }

  if (/remote[_\s-]*desktop[_\s-]*commander|desktop[_\s-]*commander/i.test(toolName)) {
    return deny("Agents must not inherit or invoke Remote Desktop Commander.");
  }

  // In a prepared session, a tracked direct child loses future hook access as
  // soon as the lead begins a verifiable kill. Keep the tombstone after reap.
  // Calls admitted before this check completes may already be in flight.
  if (payload.hookEventName !== "PostToolUse" &&
      (process.env.LS_AGENT_ADMISSION_DIR || process.env.LS_POLICY_SNAPSHOT)) {
    const active = getActiveWorktreeRoot(payload);
    const grant = active && getTaskWritePolicy(active, taskWriteAllowlists);
    const check = admissionControl(process.env.LS_AGENT_ADMISSION_DIR, process.env.LS_POLICY_SNAPSHOT,
                                   grant, "check", payload, payload.conversationId);
    if (check.decision !== "allow") return check;
    if (check.childScope) {
      const safeTools=new Set(["view_file","read_file","list_dir","find_by_name","grep_search","send_message"]);
      if (WORKTREE_WRITE_PATH_FIELDS[toolName]) {
        const requested=payload?.toolCall?.args?.[WORKTREE_WRITE_PATH_FIELDS[toolName]];
        if (typeof requested !== "string" || !path.isAbsolute(requested) ||
            !check.childScope.files.some(f=>path.join(active,f) === requested)) return deny("File is outside the child scope");
      } else if (!safeTools.has(toolName)) return deny("Tool is outside the child scope");
    }
  }

  const worktreeWriteDecision = evaluateWorktreeWriteTool(toolName, payload, taskWriteAllowlists);
  if (worktreeWriteDecision) return worktreeWriteDecision;

  if (BLOCKED_WRITE_TOOLS.has(toolName)) {
    return deny("Agent file-write tools are disabled until the infrastructure gates are complete.");
  }

  if (!ALLOWED_TOOLS.has(toolName)) {
    return deny("Tool '" + toolName + "' is not explicitly allowlisted; default-deny policy applies.");
  }

  const readPathDecision = evaluateReadPathTool(toolName, payload);
  if (readPathDecision) return readPathDecision;

  if (toolName === "invoke_subagent") {
    const active = getActiveWorktreeRoot(payload);
    const grant = active && getTaskWritePolicy(active, taskWriteAllowlists);
    const args = payload?.toolCall?.args;
    const type = args?.TypeName ?? args?.type_name;
    if (!args || typeof args !== "object" || Array.isArray(args) || typeof type !== "string" ||
        !type.trim() || Object.hasOwn(args,"subagents")) return deny("Only a single named subagent can be admitted");
    const result=admissionControl(process.env.LS_AGENT_ADMISSION_DIR, process.env.LS_POLICY_SNAPSHOT, grant, "admit", payload, payload.conversationId);
    return result.decision === "allow" ? allow() : result;
  }
  if (toolName === "manage_subagents" && payload?.toolCall?.args?.Action === "kill") {
    const active=getActiveWorktreeRoot(payload), grant=active && getTaskWritePolicy(active,taskWriteAllowlists);
    const value={...payload,targetIds:payload.toolCall.args.ConversationIds};
    const action=payload.hookEventName === "PostToolUse" ? "postKill" : "preKill";
    const decision=admissionControl(process.env.LS_AGENT_ADMISSION_DIR,process.env.LS_POLICY_SNAPSHOT,grant,action,value,payload.conversationId);
    // Unknown or non-leaf kills remain permitted, but never release a reservation.
    return action === "postKill" ? {} : allow();
  }
  if (payload.hookEventName === "PostToolUse") return {};
  if (toolName !== "run_command") return allow();
  return evaluateRunCommand(payload, taskWriteAllowlists);
}

if (process.argv[1] && import.meta.url === pathToFileURL(path.resolve(process.argv[1])).href) {
  try {
    if (process.argv[2] === "--child-scope") {
      try {
      const action=process.argv[3], target=process.argv[4], requested=process.argv.slice(6);
      const grant=getTaskWritePolicy(process.cwd());
      const result=admissionControl(process.env.LS_AGENT_ADMISSION_DIR,process.env.LS_POLICY_SNAPSHOT,grant,"scopeStatus",target);
      const scope=result.childScope;
      if (result.decision !== "allow" || !scope || (action === "revoke" ? !scope.revoked :
          action !== "bind" || scope.revoked || Date.parse(scope.expiresAt) <= Date.now() || JSON.stringify(scope.files)!==JSON.stringify(requested)))
        throw Error("Scope was not applied by the native hook");
      console.log(JSON.stringify({status:"CURRENT_SCOPE",scope}));
      } catch (error) { console.log(JSON.stringify(deny(error.message))); process.exitCode=1; }
    } else if (process.argv[2] === "--capacity") {
      const action=process.argv[3], extra=process.argv[4];
      const grant=getTaskWritePolicy(process.cwd());
      if (!((action === "status" && extra === undefined) || (action === "set" && /^(?:[1-9]|1[0-6])$/.test(extra || "")))) throw Error("Invalid capacity command");
      // A set is applied only by PreToolUse, where the conversation identity is trusted.
      const result=admissionControl(process.env.LS_AGENT_ADMISSION_DIR, process.env.LS_POLICY_SNAPSHOT, grant, "status");
      console.log(JSON.stringify(result));
      if (result.decision !== "allow") process.exitCode=1;
    } else {
    const input = fs.readFileSync(0, "utf8");
    if (input.length > 65536) {
      process.stdout.write(JSON.stringify(deny("Policy input exceeded the size limit.")));
    } else {
      process.stdout.write(JSON.stringify(evaluate(JSON.parse(input))));
    }
    }
  } catch {
    process.stdout.write(JSON.stringify(deny("Policy input was invalid; request denied closed.")));
  }
}

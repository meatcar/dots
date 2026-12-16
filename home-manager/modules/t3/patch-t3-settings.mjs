import fs from "node:fs";
import os from "node:os";
import path from "node:path";

const home = process.env.HOME || os.homedir();
const shimPath = path.join(home, ".local", "bin", "amp-acp");
const bundlePath = path.join(home, ".local", "lib", "amp-acp", "index.js");

const DEFAULT_AMP_PROVIDER = {
  driver: "acpRegistry",
  displayName: "Amp",
  accentColor: "#9300ac",
  enabled: true,
  config: {
    agentId: "amp-acp",
    distribution: "auto",
    registryIconUrl: "https://cdn.agentclientprotocol.com/registry/v1/latest/amp-acp.svg",
  },
};

function parseArgs(argv) {
  const opts = {
    settings: null,
    t3Dir: null,
    commandPath: null,
    ifConfigured: false,
    revert: false,
    remote: false,
    bundle: null,
  };
  for (let i = 0; i < argv.length; i += 1) {
    const arg = argv[i];
    if (arg === "--options-file") {
      const file = argv[++i];
      if (!file) throw new Error("--options-file requires a path");
      const loaded = JSON.parse(fs.readFileSync(file, "utf8"));
      if (loaded.settings) opts.settings = loaded.settings;
      if (loaded.t3Dir) opts.t3Dir = loaded.t3Dir;
      if (loaded.commandPath) opts.commandPath = loaded.commandPath;
      if (loaded.ifConfigured) opts.ifConfigured = true;
      if (loaded.revert) opts.revert = true;
      opts.remote = true;
      if (!opts.commandPath && !opts.revert)
        opts.bundle = path.join(path.dirname(file), "index.js");
    } else if (arg === "--bundle") {
      opts.bundle = argv[++i];
    } else if (arg === "--settings") {
      opts.settings = argv[++i] ?? null;
    } else if (arg === "--command-path") {
      opts.commandPath = argv[++i] ?? null;
    } else if (arg === "--if-configured" || arg === "--no-create") {
      opts.ifConfigured = true;
    } else if (arg === "--revert") {
      opts.revert = true;
    } else {
      throw new Error(`unknown argument: ${arg}`);
    }
  }
  if (!opts.settings) {
    const t3Dir = opts.t3Dir || path.join(home, ".t3", "userdata");
    opts.settings = path.join(t3Dir, "settings.json");
  }
  if (opts.bundle) opts.commandPath = shimPath;
  if (!opts.revert && !opts.commandPath) {
    throw new Error("missing required --command-path <value>");
  }
  return opts;
}

function writeAtomic(filePath, contents, mode) {
  const dir = path.dirname(filePath);
  fs.mkdirSync(dir, { recursive: true, mode: 0o700 });
  const tmpPath = `${filePath}.tmp.${process.pid}`;
  fs.writeFileSync(tmpPath, contents, { mode, flag: "wx" });
  fs.renameSync(tmpPath, filePath);
}

function writeJsonAtomic(filePath, data, mode) {
  writeAtomic(filePath, `${JSON.stringify(data, null, 2)}\n`, mode);
}

// Only replace a shim we installed. An existing executable or symlink may
// belong to another package manager, even if its name is amp-acp.
function manageShim(opts) {
  if (!opts.bundle && (opts.remote || opts.commandPath === shimPath)) return;
  const shim = fs.readFileSync(new URL("./amp-acp.sh", import.meta.url));
  const bin = fs.lstatSync(shimPath, { throwIfNoEntry: false });
  const managed =
    bin?.isFile() && bin.size === shim.length && fs.readFileSync(shimPath).equals(shim);
  if (!opts.bundle) {
    if (managed) {
      fs.unlinkSync(shimPath);
      fs.rmSync(bundlePath, { force: true });
    }
    return;
  }
  if (bin && !managed) {
    throw new Error(
      `refusing to replace ${shimPath}. Use --command to select an existing executable`,
    );
  }
  const bundle = fs.lstatSync(bundlePath, { throwIfNoEntry: false });
  if (bundle && (!managed || !bundle.isFile())) {
    throw new Error(`refusing to replace unmanaged bundle at ${bundlePath}`);
  }
  writeAtomic(bundlePath, fs.readFileSync(opts.bundle), 0o644);
  writeAtomic(shimPath, shim, 0o755);
}

function main() {
  const opts = parseArgs(process.argv.slice(2));
  const exists = fs.existsSync(opts.settings);
  let mode = 0o600;
  let data = {};

  if (exists) {
    mode = fs.statSync(opts.settings).mode & 0o777;
    const raw = fs.readFileSync(opts.settings, "utf8");
    const parsed = JSON.parse(raw);
    if (parsed === null || typeof parsed !== "object" || Array.isArray(parsed)) {
      throw new Error(`${opts.settings} must contain a JSON object`);
    }
    data = parsed;
  } else if (opts.revert || opts.ifConfigured) {
    console.log(`skipped: ${opts.settings} does not exist`);
    return;
  }

  if (
    data.providerInstances !== undefined &&
    (data.providerInstances === null ||
      typeof data.providerInstances !== "object" ||
      Array.isArray(data.providerInstances))
  ) {
    throw new Error(`${opts.settings}: providerInstances must be a JSON object`);
  }

  const providers = data.providerInstances ?? {};
  const existing = providers.acpRegistry_amp;

  if (opts.revert) {
    if (
      !existing ||
      typeof existing !== "object" ||
      !existing.config ||
      typeof existing.config !== "object" ||
      !Object.prototype.hasOwnProperty.call(existing.config, "commandPath")
    ) {
      console.log(`unchanged: ${opts.settings} has no acpRegistry_amp commandPath`);
      return;
    }
    delete existing.config.commandPath;
    writeJsonAtomic(opts.settings, data, mode);
    console.log(`reverted: removed acpRegistry_amp.config.commandPath in ${opts.settings}`);
    return;
  }

  if (!existing && opts.ifConfigured) {
    console.log(`skipped: acpRegistry_amp is not configured in ${opts.settings}`);
    return;
  }

  const provider = existing ?? DEFAULT_AMP_PROVIDER;
  if (typeof provider !== "object" || Array.isArray(provider)) {
    throw new Error(`${opts.settings}: providerInstances.acpRegistry_amp must be an object`);
  }
  if (
    provider.config !== undefined &&
    (provider.config === null ||
      typeof provider.config !== "object" ||
      Array.isArray(provider.config))
  ) {
    throw new Error(`${opts.settings}: providerInstances.acpRegistry_amp.config must be an object`);
  }

  // Validate eligibility before touching either install path. Refresh the
  // pinned bundle even when the existing commandPath is already correct.
  if (opts.bundle) manageShim(opts);
  const config = provider.config ?? {};
  if (config.commandPath === opts.commandPath) {
    console.log(
      `unchanged: ${opts.settings} already sets acpRegistry_amp.config.commandPath=${opts.commandPath}`,
    );
  } else {
    providers.acpRegistry_amp = {
      ...provider,
      config: { ...config, commandPath: opts.commandPath },
    };
    data.providerInstances = providers;
    writeJsonAtomic(opts.settings, data, mode);
    console.log(
      `${existing ? "updated" : "created"}: ${opts.settings} -> acpRegistry_amp.config.commandPath=${opts.commandPath}`,
    );
  }
  if (!opts.bundle) manageShim(opts);
}

try {
  main();
} catch (error) {
  console.error(`patch-t3-settings: ${error instanceof Error ? error.message : String(error)}`);
  process.exit(1);
}

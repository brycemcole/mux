import Foundation

enum TUIDiscoveryService {
    /// Fast, synchronous heuristic using the session preset, terminal title, and current visible screen buffer.
    static func quickLocalEstimate(for session: TerminalSession) -> TUIDiscoveryResult {
        let screenLines = session.visibleScreenLines()
        let screenText = screenLines.joined(separator: "\n")
        let lowerScreen = screenText.lowercased()

        let detectedTool = detectToolLocally(
            preset: session.activePreset,
            terminalTitle: session.terminalTitle,
            lowerScreen: lowerScreen
        )

        var state = TUICurrentState()
        extractVisibleModelAndEffort(from: screenLines, tool: detectedTool, into: &state)

        let fallbackModels = TUICommandCatalog.fallbackModels(for: detectedTool)
        let fallbackEfforts: [TUIEffortOption] = switch detectedTool {
        case .claude: TUIEffortOption.defaultClaudeEfforts
        case .codex: TUIEffortOption.defaultCodexEfforts
        case .agy, .opencode, .unknown: []
        }

        return TUIDiscoveryResult(
            detectedTool: detectedTool,
            paneCommand: nil,
            panePath: nil,
            currentState: state,
            models: fallbackModels,
            effortOptions: fallbackEfforts,
            discoveredCommands: [],
            discoveredSkills: [],
            sourceSummary: "Live screen"
        )
    }

    /// Out-of-band read-only SSH discovery of active TUI process, models, effort levels, current config, and custom commands/skills.
    static func discover(
        for session: TerminalSession,
        forcedTool: TUIToolKind? = nil
    ) async -> TUIDiscoveryResult {
        let local = quickLocalEstimate(for: session)
        guard session.state.isConnected else {
            var offline = local
            if let forcedTool {
                offline.detectedTool = forcedTool
                offline.models = TUICommandCatalog.fallbackModels(for: forcedTool)
            }
            return offline
        }

        let targetSession = session.activeTmuxSessionName ?? ""
        let hintTool = (forcedTool ?? (local.detectedTool == .unknown ? nil : local.detectedTool))?.rawValue ?? ""
        let command = buildRemoteDiscoveryCommand(
            tmuxSession: targetSession,
            forcedTool: forcedTool?.rawValue ?? "",
            hintTool: hintTool
        )

        do {
            let output = try await session.executeRemoteCommand(command)
            if let parsed = parseRemoteJSON(output, localFallback: local, forcedTool: forcedTool) {
                return parsed
            }
        } catch {
            // Fall back to local screen estimate if remote discovery fails.
        }

        var fallback = local
        if let forcedTool {
            fallback.detectedTool = forcedTool
            fallback.models = TUICommandCatalog.fallbackModels(for: forcedTool)
        }
        return fallback
    }

    private static func detectToolLocally(
        preset: LaunchPreset,
        terminalTitle: String,
        lowerScreen: String
    ) -> TUIToolKind {
        if lowerScreen.contains("claude code")
            || lowerScreen.contains("claude-opus")
            || lowerScreen.contains("claude-sonnet")
            || lowerScreen.contains("claude-haiku")
            || lowerScreen.contains("claude-fable")
            || lowerScreen.contains("shift+tab to cycle")
        {
            return .claude
        }
        if lowerScreen.contains("openai codex")
            || lowerScreen.contains("codex cli")
            || lowerScreen.contains("context left")
            || (lowerScreen.contains("gpt-5") && lowerScreen.contains("for shortcuts"))
            || (lowerScreen.contains("gpt-6") && lowerScreen.contains("for shortcuts"))
        {
            return .codex
        }
        if lowerScreen.contains("antigravity")
            || lowerScreen.contains("always-proceed")
            || (lowerScreen.contains("gemini") && lowerScreen.contains("/model"))
        {
            return .agy
        }
        if lowerScreen.contains("opencode")
            || (lowerScreen.contains("/models") && lowerScreen.contains("/sessions"))
        {
            return .opencode
        }

        let lowerTitle = terminalTitle.lowercased()
        if lowerTitle.contains("claude") { return .claude }
        if lowerTitle.contains("codex") { return .codex }
        if lowerTitle.contains("agy") || lowerTitle.contains("antigravity") { return .agy }
        if lowerTitle.contains("opencode") { return .opencode }

        switch preset {
        case .claude: return .claude
        case .codex: return .codex
        case .agy: return .agy
        case .opencode: return .opencode
        case .cliProfile(let profile):
            switch profile.tool {
            case .claude: return .claude
            case .codex: return .codex
            case .agy: return .agy
            case .opencode: return .opencode
            case .custom: return .unknown
            }
        default:
            return .unknown
        }
    }

    private static let claudeModelRegex = try? NSRegularExpression(pattern: #"(claude-[a-z0-9.\-]+|(?:Opus|Sonnet|Haiku|Fable)\s+\d+(?:\.\d+)?)"#, options: [.caseInsensitive])
    private static let codexModelRegex = try? NSRegularExpression(pattern: #"(gpt-[a-z0-9.\-]+|o[1-9][a-z0-9.\-]*|anthropic/[a-z0-9.\-]+)"#, options: [.caseInsensitive])
    private static let agyModelRegex = try? NSRegularExpression(pattern: #"(Gemini\s+[^·|\n]+)"#, options: [.caseInsensitive])

    private static func extractVisibleModelAndEffort(
        from lines: [String],
        tool: TUIToolKind,
        into state: inout TUICurrentState
    ) {
        let recent = lines.suffix(12)
        for line in recent.reversed() {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let lower = trimmed.lowercased()

            if state.effort == nil {
                for level in ["xhigh", "ultra", "max", "high", "medium", "low"] {
                    if lower.contains("(\(level))")
                        || lower.contains("effort: \(level)")
                        || lower.contains("· \(level)")
                    {
                        state.effort = level
                        break
                    }
                }
            }

            if state.model == nil {
                let regex: NSRegularExpression? = switch tool {
                case .claude: claudeModelRegex
                case .codex: codexModelRegex
                case .agy: agyModelRegex
                case .opencode, .unknown: nil
                }
                if let regex, let match = firstRegexMatch(in: trimmed, regex: regex) {
                    state.model = tool == .agy ? match.trimmingCharacters(in: .whitespacesAndNewlines) : match
                }
            }
        }
    }

    private static func firstRegexMatch(in text: String, regex: NSRegularExpression) -> String? {
        let range = NSRange(text.startIndex..., in: text)
        guard let match = regex.firstMatch(in: text, range: range),
              let swiftRange = Range(match.range(at: 1), in: text)
        else { return nil }
        return String(text[swiftRange])
    }

    private static func shQuote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    private static func buildRemoteDiscoveryCommand(
        tmuxSession: String,
        forcedTool: String,
        hintTool: String
    ) -> String {
        let pyScript = #"""
import glob, json, os, re, subprocess, sys

tmux_session = sys.argv[1] if len(sys.argv) > 1 else ""
forced_tool = sys.argv[2] if len(sys.argv) > 2 else ""
hint_tool = sys.argv[3] if len(sys.argv) > 3 else ""

def run(cmd):
    try:
        out = subprocess.check_output(cmd, stderr=subprocess.DEVNULL, timeout=2)
        return out.decode("utf-8", "replace").strip()
    except Exception:
        return ""

pane_cmd = ""
pane_path = ""
pane_title = ""
pane_pid = ""
env_map = {}

if tmux_session:
    fmt = "#{pane_current_command}\t#{pane_current_path}\t#{pane_title}\t#{pane_pid}"
    raw = run(["tmux", "display-message", "-p", "-t", tmux_session, fmt])
    if raw:
        parts = raw.split("\t")
        if len(parts) >= 4:
            pane_cmd, pane_path, pane_title, pane_pid = parts[:4]
    env_raw = run(["tmux", "show-environment", "-t", tmux_session])
    for line in env_raw.splitlines():
        if "=" in line and not line.startswith("-"):
            k, v = line.split("=", 1)
            env_map[k] = v
else:
    fmt = "#{session_attached}\t#{window_active}\t#{pane_active}\t#{pane_current_command}\t#{pane_current_path}\t#{pane_title}\t#{pane_pid}"
    raw = run(["tmux", "list-panes", "-a", "-F", fmt])
    fallback_parts = None
    for line in raw.splitlines():
        parts = line.split("\t")
        if len(parts) < 7:
            continue
        attached = int(parts[0]) if parts[0].isdigit() else 0
        if attached > 0 and parts[1] == "1" and parts[2] == "1":
            pane_cmd, pane_path, pane_title, pane_pid = parts[3:7]
            break
        if fallback_parts is None and parts[2] == "1":
            fallback_parts = parts[3:7]
    if not pane_cmd and fallback_parts:
        pane_cmd, pane_path, pane_title, pane_pid = fallback_parts

proc_blob = f"{pane_cmd} {pane_title}".lower()
if pane_pid.isdigit():
    children = run(["pgrep", "-P", pane_pid])
    pids = [pane_pid] + [p for p in children.splitlines() if p.isdigit()]
    for pid in pids[:8]:
        args = run(["ps", "-o", "comm=,args=", "-p", pid]).lower()
        proc_blob += " " + args

def detect_tool():
    if forced_tool in ("claude", "codex", "agy", "opencode"):
        return forced_tool
    if re.search(r"\bclaude\b", proc_blob):
        return "claude"
    if re.search(r"\bcodex\b", proc_blob):
        return "codex"
    if re.search(r"\bagy\b|antigravity", proc_blob):
        return "agy"
    if re.search(r"\bopencode\b", proc_blob):
        return "opencode"
    if hint_tool in ("claude", "codex", "agy", "opencode"):
        return hint_tool
    return "unknown"

tool = detect_tool()
real_home = env_map.get("HOME") or os.path.expanduser("~")
claude_dir = env_map.get("CLAUDE_CONFIG_DIR") or os.path.join(real_home, ".claude")
codex_dir = env_map.get("CODEX_HOME") or os.path.join(real_home, ".codex")
agy_dir = os.path.join(real_home, ".gemini", "antigravity-cli")
xdg_config = env_map.get("XDG_CONFIG_HOME") or os.path.join(real_home, ".config")
opencode_dir = os.path.join(xdg_config, "opencode")

state = {}
models = []
efforts = []
commands = []
skills = []
sources = []

def load_json(path):
    try:
        with open(path, "r", encoding="utf-8") as f:
            return json.load(f)
    except Exception:
        return None

def parse_frontmatter(path):
    name = ""
    desc = ""
    try:
        with open(path, "r", encoding="utf-8", errors="replace") as f:
            head = f.read(1600)
        if head.startswith("---"):
            end = head.find("\n---", 3)
            if end != -1:
                fm = head[3:end]
                for line in fm.splitlines():
                    if line.startswith("name:") and not name:
                        name = line.split(":", 1)[1].strip().strip('"\'')
                    elif line.startswith("description:") and not desc:
                        desc = line.split(":", 1)[1].strip().strip('"\'')
        if not desc:
            for line in head.splitlines():
                s = line.strip()
                if s and not s.startswith("#") and not s.startswith("---"):
                    desc = s[:120]
                    break
    except Exception:
        pass
    return name, desc

def scan_skills(dirs, prefix, seen):
    out = []
    for base in dirs:
        if not base or not os.path.isdir(base):
            continue
        for entry in sorted(os.listdir(base)):
            skill_md = os.path.join(base, entry, "SKILL.md")
            if not os.path.isfile(skill_md):
                continue
            fm_name, desc = parse_frontmatter(skill_md)
            slug = (fm_name or entry).strip()
            if not slug or slug in seen:
                continue
            seen.add(slug)
            out.append({
                "command": f"{prefix}{slug}",
                "title": slug,
                "description": desc or "Installed skill"
            })
            if len(out) >= 40:
                return out
    return out

def scan_md_commands(dirs, prefix, seen):
    out = []
    for base in dirs:
        if not base or not os.path.isdir(base):
            continue
        for root, _, files in os.walk(base):
            for fname in sorted(files):
                if not fname.endswith(".md"):
                    continue
                rel = os.path.relpath(os.path.join(root, fname), base)
                slug = os.path.splitext(rel)[0].replace(os.sep, ":")
                if not slug or slug in seen:
                    continue
                seen.add(slug)
                _, desc = parse_frontmatter(os.path.join(root, fname))
                out.append({
                    "command": f"{prefix}{slug}",
                    "title": slug,
                    "description": desc or "Custom command"
                })
                if len(out) >= 40:
                    return out
    return out

if tool == "claude":
    settings = load_json(os.path.join(claude_dir, "settings.json")) or {}
    if isinstance(settings.get("model"), str):
        state["model"] = settings["model"]
    if isinstance(settings.get("effortLevel"), str):
        state["effort"] = settings["effortLevel"]
    if isinstance(settings.get("alwaysThinkingEnabled"), bool):
        state["alwaysThinking"] = settings["alwaysThinkingEnabled"]
    if isinstance(settings.get("outputStyle"), str) and settings["outputStyle"]:
        state["mode"] = settings["outputStyle"]

    catalog_files = sorted(
        glob.glob(os.path.join(claude_dir, "cache", "model-catalog", "*-cc.json")),
        key=os.path.getmtime,
        reverse=True,
    )
    seen_ids = set()
    if catalog_files:
        cat_doc = load_json(catalog_files[0]) or {}
        cat = cat_doc.get("catalog") or {}
        cat_state = cat.get("state") or {}
        if isinstance(cat_state.get("model"), str) and cat_state["model"]:
            state["model"] = cat_state["model"]
        thinking_state = cat_state.get("thinking") or {}
        if isinstance(thinking_state.get("effort"), str) and thinking_state["effort"]:
            state["effort"] = thinking_state["effort"]
        cat_models = (cat.get("config") or {}).get("models") or []
        if cat_models:
            sources.append("Claude model catalog")
        for m in cat_models:
            mid = m.get("id")
            if not mid or mid in seen_ids:
                continue
            seen_ids.add(mid)
            thinking = m.get("thinking") or {}
            m_efforts = []
            for eo in thinking.get("effort_options") or []:
                eid = eo.get("id")
                if not eid:
                    continue
                badge = (eo.get("badge") or {}).get("message") if isinstance(eo.get("badge"), dict) else None
                tip = (eo.get("tooltip") or {}).get("content") if isinstance(eo.get("tooltip"), dict) else None
                m_efforts.append({
                    "id": eid,
                    "name": eo.get("name") or eid.capitalize(),
                    "badge": badge,
                    "description": tip,
                })
            sec = "main" if m.get("section") == "main" else "overflow"
            models.append({
                "id": mid,
                "displayName": m.get("name") or mid,
                "shortName": m.get("short_name"),
                "description": m.get("description"),
                "section": sec,
                "defaultEffort": "medium" if any(e["id"] == "medium" for e in m_efforts) else (m_efforts[0]["id"] if m_efforts else None),
                "effortOptions": m_efforts,
            })
            if not efforts and m_efforts:
                efforts = m_efforts

    gw = load_json(os.path.join(claude_dir, "cache", "gateway-models.json")) or {}
    gw_models = gw.get("models") or []
    if gw_models:
        sources.append("Gateway models")
        for m in gw_models:
            mid = m.get("id")
            if not mid or mid in seen_ids:
                continue
            seen_ids.add(mid)
            models.append({
                "id": mid,
                "displayName": m.get("display_name") or mid,
                "shortName": None,
                "description": m.get("description"),
                "section": "gateway",
                "defaultEffort": None,
                "effortOptions": [],
            })

    seen_cmds = set()
    cmd_dirs = [os.path.join(claude_dir, "commands")]
    skill_dirs = [os.path.join(claude_dir, "skills"), os.path.join(real_home, ".agents", "skills")]
    if pane_path:
        cmd_dirs.insert(0, os.path.join(pane_path, ".claude", "commands"))
        skill_dirs.insert(0, os.path.join(pane_path, ".claude", "skills"))
    commands = scan_md_commands(cmd_dirs, "/", seen_cmds)
    skills = scan_skills(skill_dirs, "/", seen_cmds)

elif tool == "opencode":
    oc_cfg = (
        load_json(os.path.join(opencode_dir, "opencode.json"))
        or load_json(os.path.join(opencode_dir, "config.json"))
        or {}
    )
    if oc_cfg:
        sources.append("OpenCode config")
    if isinstance(oc_cfg.get("model"), str) and oc_cfg["model"]:
        state["model"] = oc_cfg["model"]
    seen_cmds = set()
    cmd_dirs = [os.path.join(opencode_dir, "commands")]
    skill_dirs = [os.path.join(opencode_dir, "skills"), os.path.join(real_home, ".agents", "skills")]
    if pane_path:
        cmd_dirs.insert(0, os.path.join(pane_path, ".opencode", "commands"))
        skill_dirs.insert(0, os.path.join(pane_path, ".opencode", "skills"))
    commands = scan_md_commands(cmd_dirs, "/", seen_cmds)
    skills = scan_skills(skill_dirs, "/", seen_cmds)

    enabled_plugins = settings.get("enabledPlugins") or {}
    installed = (load_json(os.path.join(claude_dir, "plugins", "installed_plugins.json")) or {}).get("plugins") or {}
    for key, entries in installed.items():
        if isinstance(enabled_plugins, dict) and enabled_plugins.get(key) is False:
            continue
        if not entries:
            continue
        install_path = (entries[0] or {}).get("installPath")
        if not install_path or not os.path.isdir(install_path):
            continue
        plugin_name = key.split("@", 1)[0]
        prefix = f"/{plugin_name}:"
        commands += scan_md_commands([os.path.join(install_path, "commands")], prefix, seen_cmds)
        skills += scan_skills([os.path.join(install_path, "skills")], prefix, seen_cmds)

elif tool == "codex":
    cfg_path = os.path.join(codex_dir, "config.toml")
    catalog_name = None
    if os.path.isfile(cfg_path):
        sources.append("Codex config")
        try:
            with open(cfg_path, "r", encoding="utf-8", errors="replace") as f:
                for line in f:
                    s = line.strip()
                    if not s or s.startswith("#") or s.startswith("["):
                        continue
                    m = re.match(r'^([A-Za-z0-9_]+)\s*=\s*"([^"]*)"', s)
                    if not m:
                        continue
                    k, v = m.group(1), m.group(2)
                    if k == "model":
                        state["model"] = v
                    elif k == "model_reasoning_effort":
                        state["effort"] = v
                    elif k == "approval_policy":
                        state["approvalPolicy"] = v
                    elif k == "sandbox_mode":
                        state["sandboxMode"] = v
                    elif k == "model_catalog_json":
                        catalog_name = v
        except Exception:
            pass

    model_files = []
    if catalog_name:
        model_files.append(os.path.join(codex_dir, catalog_name) if not os.path.isabs(catalog_name) else catalog_name)
    model_files.append(os.path.join(codex_dir, "models_cache.json"))

    seen_ids = set()
    for mf in model_files:
        doc = load_json(mf)
        if not isinstance(doc, dict):
            continue
        raw_models = doc.get("models") or []
        if not raw_models:
            continue
        sources.append(os.path.basename(mf))
        for m in raw_models:
            if m.get("visibility") and m.get("visibility") != "list":
                continue
            slug = m.get("slug") or m.get("id")
            if not slug or slug in seen_ids:
                continue
            seen_ids.add(slug)
            m_efforts = []
            for r in m.get("supported_reasoning_levels") or []:
                eid = r.get("effort")
                if not eid:
                    continue
                m_efforts.append({
                    "id": eid,
                    "name": eid.upper() if eid == "xhigh" else eid.capitalize(),
                    "badge": "Default" if eid == m.get("default_reasoning_level") else None,
                    "description": r.get("description"),
                })
            sec = "main" if len(models) < 12 else "overflow"
            models.append({
                "id": slug,
                "displayName": m.get("display_name") or slug,
                "shortName": None,
                "description": m.get("description"),
                "section": sec,
                "defaultEffort": m.get("default_reasoning_level"),
                "effortOptions": m_efforts,
            })
            if not efforts and m_efforts:
                efforts = m_efforts
        if models:
            break

    seen_cmds = set()
    prompt_dirs = [os.path.join(codex_dir, "prompts")]
    skill_dirs = [os.path.join(codex_dir, "skills"), os.path.join(real_home, ".agents", "skills")]
    if pane_path:
        skill_dirs.insert(0, os.path.join(pane_path, ".codex", "skills"))
    commands = scan_md_commands(prompt_dirs, "/prompts:", seen_cmds)
    skills = scan_skills(skill_dirs, "$", seen_cmds)

elif tool == "agy":
    settings = load_json(os.path.join(agy_dir, "settings.json")) or {}
    if settings:
        sources.append("Agy settings")
    if isinstance(settings.get("model"), str) and settings["model"]:
        state["model"] = settings["model"]
        m_eff = re.search(r"\((Low|Medium|High|Max|Extra)\)", settings["model"], re.I)
        if m_eff:
            state["effort"] = m_eff.group(1).lower()
    if isinstance(settings.get("agentMode"), str) and settings["agentMode"]:
        state["mode"] = settings["agentMode"]
    if isinstance(settings.get("toolPermission"), str) and settings["toolPermission"]:
        state["approvalPolicy"] = settings["toolPermission"]

    seen_cmds = set()
    skill_dirs = [
        os.path.join(real_home, ".agents", "skills"),
        os.path.join(agy_dir, "builtin", "skills"),
    ]
    if pane_path:
        skill_dirs.insert(0, os.path.join(pane_path, ".agents", "skills"))
    skills = scan_skills(skill_dirs, "/", seen_cmds)

elif tool == "opencode":
    oc_cfg = (
        load_json(os.path.join(opencode_dir, "opencode.json"))
        or load_json(os.path.join(opencode_dir, "config.json"))
        or {}
    )
    if oc_cfg:
        sources.append("OpenCode config")
    if isinstance(oc_cfg.get("model"), str) and oc_cfg["model"]:
        state["model"] = oc_cfg["model"]
    seen_cmds = set()
    cmd_dirs = [os.path.join(opencode_dir, "commands")]
    skill_dirs = [os.path.join(opencode_dir, "skills"), os.path.join(real_home, ".agents", "skills")]
    if pane_path:
        cmd_dirs.insert(0, os.path.join(pane_path, ".opencode", "commands"))
        skill_dirs.insert(0, os.path.join(pane_path, ".opencode", "skills"))
    commands = scan_md_commands(cmd_dirs, "/", seen_cmds)
    skills = scan_skills(skill_dirs, "/", seen_cmds)

payload = {
    "detectedTool": tool,
    "paneCommand": pane_cmd or None,
    "panePath": pane_path or None,
    "currentState": state,
    "models": models,
    "effortOptions": efforts,
    "discoveredCommands": commands,
    "discoveredSkills": skills,
    "sourceSummary": " · ".join(sources) if sources else None,
}
print(json.dumps(payload, ensure_ascii=False))
"""#

        let pathPrefix = "export PATH=\"/opt/homebrew/bin:/usr/local/bin:$HOME/.local/bin:$PATH\"; "
        return pathPrefix
            + "python3 -c \(shQuote(pyScript)) \(shQuote(tmuxSession)) \(shQuote(forcedTool)) \(shQuote(hintTool)) 2>/dev/null || true"
    }

    private struct RawPayload: Decodable {
        let detectedTool: String?
        let paneCommand: String?
        let panePath: String?
        let currentState: TUICurrentState?
        let models: [RawModel]?
        let effortOptions: [RawEffort]?
        let discoveredCommands: [RawCommand]?
        let discoveredSkills: [RawCommand]?
        let sourceSummary: String?
    }

    private struct RawEffort: Decodable {
        let id: String
        let name: String?
        let badge: String?
        let description: String?
    }

    private struct RawModel: Decodable {
        let id: String
        let displayName: String?
        let shortName: String?
        let description: String?
        let section: String?
        let defaultEffort: String?
        let effortOptions: [RawEffort]?
    }

    private struct RawCommand: Decodable {
        let command: String
        let title: String?
        let description: String?
    }

    private static func parseRemoteJSON(
        _ rawOutput: String,
        localFallback: TUIDiscoveryResult,
        forcedTool: TUIToolKind?
    ) -> TUIDiscoveryResult? {
        guard let jsonLine = rawOutput
            .split(whereSeparator: \.isNewline)
            .reversed()
            .first(where: { $0.trimmingCharacters(in: .whitespaces).hasPrefix("{") }),
              let data = String(jsonLine).data(using: .utf8),
              let decoded = try? JSONDecoder().decode(RawPayload.self, from: data)
        else {
            return nil
        }

        let remoteTool = TUIToolKind(rawValue: decoded.detectedTool ?? "") ?? .unknown
        let tool = forcedTool ?? (remoteTool != .unknown ? remoteTool : localFallback.detectedTool)

        var mergedState = decoded.currentState ?? TUICurrentState()
        if mergedState.model == nil, let visibleModel = localFallback.currentState.model {
            mergedState.model = visibleModel
        }
        if mergedState.effort == nil, let visibleEffort = localFallback.currentState.effort {
            mergedState.effort = visibleEffort
        }

        let parsedModels: [TUIModelOption] = (decoded.models ?? []).map { raw in
            let section = TUIModelSection(rawValue: raw.section ?? "main") ?? .main
            let modelEfforts = (raw.effortOptions ?? []).map {
                TUIEffortOption(
                    id: $0.id,
                    name: $0.name ?? TUIEffortOption.displayName(for: $0.id),
                    badge: $0.badge,
                    description: $0.description
                )
            }
            return TUIModelOption(
                id: raw.id,
                displayName: raw.displayName ?? raw.id,
                shortName: raw.shortName,
                description: raw.description,
                section: section,
                defaultEffort: raw.defaultEffort,
                effortOptions: modelEfforts
            )
        }

        let finalModels = parsedModels.isEmpty ? TUICommandCatalog.fallbackModels(for: tool) : parsedModels

        let parsedEfforts: [TUIEffortOption] = (decoded.effortOptions ?? []).map {
            TUIEffortOption(
                id: $0.id,
                name: $0.name ?? TUIEffortOption.displayName(for: $0.id),
                badge: $0.badge,
                description: $0.description
            )
        }

        let discoveredCommands: [TUISlashCommand] = (decoded.discoveredCommands ?? []).map { raw in
            TUISlashCommand(
                id: "cmd-\(raw.command)",
                command: raw.command,
                title: raw.title ?? raw.command,
                description: raw.description ?? "Custom command",
                category: .custom,
                systemImage: "terminal",
                sendsImmediately: false
            )
        }

        let discoveredSkills: [TUISlashCommand] = (decoded.discoveredSkills ?? []).map { raw in
            TUISlashCommand(
                id: "skill-\(raw.command)",
                command: raw.command,
                title: raw.title ?? raw.command,
                description: raw.description ?? "Installed skill",
                category: .custom,
                systemImage: "wrench.and.screwdriver",
                sendsImmediately: false
            )
        }

        return TUIDiscoveryResult(
            detectedTool: tool,
            paneCommand: decoded.paneCommand,
            panePath: decoded.panePath,
            currentState: mergedState,
            models: finalModels,
            effortOptions: parsedEfforts,
            discoveredCommands: discoveredCommands,
            discoveredSkills: discoveredSkills,
            sourceSummary: decoded.sourceSummary ?? localFallback.sourceSummary
        )
    }
}

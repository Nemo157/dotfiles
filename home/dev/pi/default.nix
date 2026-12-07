{
  config,
  lib,
  pkgs,
  osConfig ? null,
  ...
}:
let
  llamaSwapConfig = osConfig.services.llama-swap;

  llamaSwapModels = lib.attrNames (
    lib.filterAttrs (_: m: (m.capabilities.out or [ "text" ]) == [ "text" ]) (
      if osConfig == null then { } else llamaSwapConfig.settings.models or { }
    )
  );

  permissionSystemLogs = "${config.xdg.stateHome}/pi/extensions/pi-permission-system/logs";

  # Cache root for the web-fetch extension. Must stay in sync with the
  # extension's own default (XDG_CACHE_HOME/pi/web-fetch, see
  # extensions/web-fetch/config.ts); it is passed to the extension explicitly
  # and granted read access via piInfrastructureReadPaths below.
  webFetchCacheDir = "${config.xdg.cacheHome}/pi/web-fetch";

  # Output root for the cli-tools `tar` tool. Same contract as
  # webFetchCacheDir: kept in sync with the extension's own default
  # (XDG_CACHE_HOME/pi/tar, see extensions/cli-tools/config.ts), passed to the
  # extension explicitly, and granted read access below so the agent can read
  # or upload the archives it creates.
  tarCacheDir = "${config.xdg.cacheHome}/pi/tar";

  # Cargo stores dependency source under CARGO_HOME (relocated to
  # $XDG_RUNTIME_DIR/cargo-home and symlinked to $XDG_RUNTIME_DIR/cargo by
  # home/dev/rust/cargo.nix): registry crates under registry/src and git deps
  # under git/checkouts. Allow read-only access so the cargo-dependency-path
  # tool's returned paths (and follow-up `read`s) don't trip an
  # external_directory prompt. Patterns cover both the CARGO_HOME symlink
  # alias and its resolved target; XDG_RUNTIME_DIR (`/run/user/<uid>`) is
  # matched with a wildcard since the uid isn't known at eval time.
  cargoSourceDirs = [
    "/run/user/*/cargo-home/registry/src"
    "/run/user/*/cargo-home/git/checkouts"
    "/run/user/*/cargo/registry/src"
    "/run/user/*/cargo/git/checkouts"
  ];

  # Typechecked copy of ./extensions; see ./typecheck.nix.
  extensions = pkgs.callPackage ./typecheck.nix {
    pi-coding-agent = config.programs.pi.package;
  };
in
{
  imports = [ ./scratch.nix ];

  xdg.configFile."pi/extensions/pi-permission-system/logs".source =
    config.lib.file.mkOutOfStoreSymlink permissionSystemLogs;

  xdg.configFile."pi/models.json" = lib.mkIf (llamaSwapConfig.enable && llamaSwapModels != [ ]) {
    text = builtins.toJSON {
      providers.llama-swap = {
        name = "llama-swap (local)";
        baseUrl = "http://${llamaSwapConfig.listenAddress}:${toString llamaSwapConfig.port}/v1";
        api = "openai-completions";
        # Dummy key: llama-swap ignores auth, but pi hides models without one.
        apiKey = "llama-swap";
        models = map (id: {
          inherit id;
          contextWindow = 81920;
          reasoning = true;
        }) llamaSwapModels;
      };
    };
  };

  home.activation.piPermissionSystemLogs = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
    run mkdir -p ${lib.escapeShellArg permissionSystemLogs}
  '';

  programs.pi = {
    enable = true;

    # Drop the bash tool at the pi level, not just via `bash = "deny"` below.
    #
    # Prompt-cache stability: pi builds the base system prompt at startup from
    # the full tool set (bash bullet + bash's `promptGuidelines`). On the first
    # turn pi-permission-system's before_agent_start filters bash out of the
    # active set and rewrites the prompt — and its sanitizer additionally runs
    # `collapseExtraBlankLines` whenever it removed something. Pi then rebuilds
    # the base prompt from the narrowed tool set, so turn 2 sends a *different*
    # system prompt (bash guideline gone, blank lines no longer collapsed) and
    # the whole provider prefix cache is rewritten once per session.
    #
    # Excluding bash up front makes the startup prompt already match the
    # filtered set: the sanitizer finds nothing to remove, returns the prompt
    # verbatim, and every turn is byte-identical.
    extraArgs = [
      "--exclude-tools"
      "bash"
    ];

    # Same setup without `extraArgs`/`wrapperAppendSystem`: bash enabled,
    # gated by `bash = "ask"` below.
    unrestrictedBinName = "pi-bash";

    # User-level MCP servers for pi's native MCP support (pi/mcp.json).
    mcpServers = {
      # Exa remote MCP. No API key for now; add one later via e.g.
      # url = "https://mcp.exa.ai/mcp?exaApiKey=..."; (agenix secret).
      exa = {
        url = "https://mcp.exa.ai/mcp";
        # Register the web search tool as a first-class Pi tool instead of
        # leaving the whole server reachable only through search/scripts.
        # Uses the original MCP tool name (unprefixed); the server's other
        # tools keep the default codemode exposure.
        toolExposure.web_search_exa = "direct";
      };
    };

    settings = {
      # Must stay false: pi-contextimate (pine-of-glass) anchors its panel on the
      # startup resource listing (`[Context]`/`[Skills]`/... rows), which
      # `showLoadedResources` skips entirely when quietStartup is set — the panel
      # then never installs and silently disappears. The listing is largely
      # subsumed by contextimate's own panel anyway.
      quietStartup = false;
      enableInstallTelemetry = false;

      theme = "base24-ansi";
      themes = [ "${./themes}" ];

      compaction = {
        enabled = false;
      };

      enabledModels = (map (id: "llama-swap/${id}") llamaSwapModels);

      packages = [
        (pkgs.callPackage ./extensions/pi-permission-system { }).packageRoot
        (pkgs.callPackage ./extensions/web-fetch { }).packageRoot
        # Source tree is the package root (no build step, no node_modules).
        "${pkgs.callPackage ./extensions/pine-of-glass { }}"
      ];

      extensions = [
        "${extensions}/cli-tools/index.ts"
        "${extensions}/file-tools/index.ts"
        "${extensions}/file-upload/index.ts"
        "${extensions}/edit-toggle/index.ts"
        "${extensions}/host-allow/index.ts"
        "${extensions}/local-agents/index.ts"
        "${extensions}/system-details/index.ts"
        "${extensions}/current-date/index.ts"
        "${extensions}/continue-turn/index.ts"
        "${extensions}/codemode-guidance/index.ts"
        # Confirm /new, /resume, /fork, /clone with uncommitted changes;
        # warn on stderr after quitting (quit can't be cancelled).
        "${extensions}/dirty-guard/index.ts"
        # Cold-cache context decimation (`/decimate`); gated on pi-cachemire's
        # cache clock. Config: `extensionSettings.decimate` below.
        "${extensions}/decimate/index.ts"
        # Diagnostic: logs a line-level diff whenever the wire system prompt
        # changes between provider requests (see pi-cachemire's
        # `cause: system prompt changed`). Drop once the churn is found.
        "${extensions}/prompt-diff/index.ts"
      ];
    };

    # Vim-style fullscreen (alt-screen) transcript navigation. Alt-screen
    # actions are matched before the editor and app actions, so any key
    # reused here shadows its editor binding; those are reassigned explicitly
    # below to keep /hotkeys honest. ctrl+shift+* only reach pi because
    # kitty's default shortcuts are cleared, and ctrl+/ because kitty sends it
    # as CSI-u (home/desktop/kitty.nix).
    # ctrl+b/ctrl+f page scrolling isn't possible: ctrl+b is the tmux prefix.
    keybindings = {
      "tui.altScreen.halfPageUp" = "ctrl+u";
      "tui.altScreen.halfPageDown" = "ctrl+d";
      "tui.altScreen.lineUp" = [
        "ctrl+y"
        "shift+up"
      ];
      "tui.altScreen.lineDown" = [
        "ctrl+e"
        "shift+down"
      ];
      "tui.altScreen.previousPrompt" = [
        "ctrl+k"
        "ctrl+shift+up"
      ];
      "tui.altScreen.nextPrompt" = [
        "ctrl+j"
        "ctrl+shift+down"
      ];
      "tui.altScreen.top" = [
        "ctrl+g"
        "ctrl+home"
      ];
      "tui.altScreen.bottom" = [
        "ctrl+shift+g"
        "ctrl+end"
      ];

      # Search keys are matched before everything else, but next/previous
      # only while the search bar is open, so ctrl+n doesn't clash with the
      # session picker's named-filter toggle.
      "tui.altScreen.search" = "ctrl+/";
      "tui.altScreen.searchNext" = [
        "ctrl+n"
        "enter"
      ];
      "tui.altScreen.searchPrevious" = [
        "ctrl+shift+n"
        "shift+enter"
      ];

      # Displaced by the scroll keys above.
      # Exit via ctrl+c twice (app.clear) or /quit instead of ctrl+d.
      "app.exit" = [ ];
      "tui.editor.deleteCharForward" = "delete";
      "tui.editor.deleteToLineStart" = [ ];
      "tui.editor.deleteToLineEnd" = [ ];
      "tui.input.newLine" = "shift+enter";
      "tui.editor.cursorLineEnd" = "end";
      "tui.editor.yank" = "alt+p";
      "app.editor.external" = "alt+e";

      # Use /model (or ctrl+l) instead.
      "app.model.cycleForward" = [ ];
      "app.model.cycleBackward" = [ ];
    };

    appendSystem = ''
      ## Linking to GitHub

      When writing links to other people's GitHub issues/PRs/commits into
      GitHub-rendered prose that triggers cross-references (commit messages,
      PR descriptions, issue/PR comments), prefer
      `https://redirect.github.com/<owner>/<repo>/...` over
      `https://github.com/<owner>/<repo>/...`. Plain links there create
      cross-reference backlinks ("mentioned this") on the target, which spams
      upstream projects.

      Use plain links (or `#123` / `owner/repo#123` shorthand) wherever a
      backlink is wanted, which is normally the case for targets in the same
      repo or the same org: those backlinks are useful tracking, not spam.
      Also use plain `github.com` links in files committed to the repo (code
      comments, docs, config), as those never create backlinks.

      ## Commit messages

      Commit messages should be wrapped at 72 columns, not
      one-sentence-per-line, with a 50 column (soft-limit) title (if
      understandable within that limit).
      Make sure you have seen the commit description when squashing in case
      it needs updates.

      ## Implementation details

      Keep implementation details (especially of other modules) out of code
      comments and commit descriptions. They couple the prose to the current
      code, make refactoring harder, and add nothing for a reviewer who
      reads the code anyway.

      ## Dependency sources

      When you need to explore the source of a library you are about to use,
      add it as a dependency first (Cargo.toml, flake input, ...) so it gets
      fetched locally, then read/rg the local copy (e.g. via
      `cargo-dependency-path` or `nix-flake-info`). Don't piece it together
      from raw.githubusercontent.com or GitHub file views with web-fetch.

      ## Rust

      In struct and enum definitions, put a blank line between fields or
      variants that span multiple lines (e.g. fields with docs or
      attributes, struct-like enum variants).

      ## Reviews

      Don't run any checks when reviewing code, assume the code runs as
      written, you're primarily reviewing for intent.
    '';

    # Lives in the wrapper next to `--exclude-tools bash`, so running the
    # `pi-bash` (bash enabled) doesn't tell the model it has no shell.
    wrapperAppendSystem = ''
      ## Pi Setup Notes

      You have no bash/shell access here: the `bash` tool is denied and a
      curated set of CLI wrappers is registered as individual tools instead.
      Which ones exist depends on the environment (e.g. version control is
      either the `jj-*` or the `git-*` set, never both), so work from the
      registered tools rather than assuming.

      If you need a command that isn't a registered tool, do not work around
      it or fabricate output. Stop and ask the user to add it to the
      `cli-tools` extension.
    '';

    extensionSettings.cli-tools = {
      inherit tarCacheDir;
    };

    # pi-decimate (extensions/decimate/README.md). Read-only to the
    # extension: `/decimate auto|shadow` toggles live in its state file
    # ($XDG_STATE_HOME/pi/decimate/state.json) and override these defaults.
    extensionSettings.decimate = {
      auto = false;
      shadow = false;
      precompute = true;
    };

    extensionSettings.web-fetch = {
      cacheDir = webFetchCacheDir;
      userAgent = "Mozilla/5.0 (X11; Linux x86_64; rv:153.0) Gecko/20100101 Firefox/153.0";
      # libarchive tools for unpacking archives / decompressing .gz etc.
      bsdtar = "${pkgs.libarchive}/bin/bsdtar";
      bsdcat = "${pkgs.libarchive}/bin/bsdcat";
      # To enable the optional `prompt` parameter, set a small model here,
      # e.g. model = "anthropic/claude-haiku-4-5"; (there is no default).
    };

    # Hosts web-fetch / upload may contact without a prompt (see
    # extensions/host-allow). Entries are hostnames or `*.domain`; trusted
    # repos can add more in `.pi/extensions/host-allow/config.json`.
    extensionSettings.host-allow = {
      web-fetch = [ ];
      upload = [ ];
    };

    extensionSettings.pi-permission-system = {
      # Live-authority chain: our local `edit-toggle` extension registers a
      # link with this name via registerAuthorizer. Naming it here is the
      # opt-in activation — without this entry the link would be inert.
      # See home/dev/pi/extensions/edit-toggle/index.ts.
      # `host-allow` (./extensions/host-allow) likewise auto-approves
      # web-fetch/upload asks whose URL host is allowlisted, globally via
      # `extensionSettings.host-allow` or per trusted repo via
      # `.pi/extensions/host-allow/config.json`.
      authorizerChain = [
        "edit-toggle"
        "host-allow"
      ];

      # The web-fetch extension writes downloads / extractions / prompt
      # answers here and hands the agent cache paths to read. Auto-allow
      # read-only tools on that directory so those follow-up reads don't
      # trigger an external_directory approval prompt. (A dynamic per-path
      # grant is not possible: the live-authority chain downgrades any allow
      # on the external_directory/path surfaces to defer.)
      # The cli-tools `tar` tool writes archives under tarCacheDir and hands
      # the agent their paths for the same reason.
      piInfrastructureReadPaths = [
        webFetchCacheDir
        tarCacheDir
      ];

      permission = {
        "*" = "ask";

        path = {
          "*" = "allow";
          "*.env" = "deny";
          "*.env.*" = "deny";
          "*.env.example" = "allow";
          "**/.ssh/**" = "deny";
          "**/.gnupg/**" = "deny";
          "**/.age/**" = "deny";
          "**/*.age" = "deny";
        };

        # Writes to a project's `.pi/` (project extensions, settings, the
        # pi-permission-system and host-allow project configs) always need
        # explicit approval. This is a `path`-family ask, which the
        # authorizer chain never lets a link approve, so edit-toggle=allow
        # doesn't cover it. Explicit `path_write` entries are appended after
        # the `path` sugar above, so these win (last match). Both the
        # absolute and cwd-relative spellings are matched.
        path_write = {
          ".pi" = "ask";
          ".pi/*" = "ask";
          "*/.pi" = "ask";
          "*/.pi/*" = "ask";
        };

        read = "allow";
        ls = "allow";
        grep = "allow";
        glob = "allow";

        # Read-only line-range yank from the file-tools extension (the
        # mutating cut-lines/paste-lines stay on the "ask" default).
        copy-lines = "allow";

        write = "ask";
        edit = "ask";

        # Codemode scripts can only act through tools (plus the `models`
        # global for classifier/image calls, which is ungated); every nested
        # tool call goes through the `tool_call` hook and is gated by its own
        # rule, so the script as a whole doesn't need approval.
        codemode = "allow";

        # Network egress via the web-fetch extension: gate each call.
        web-fetch = "ask";

        # Outbound file/data upload (exfiltration channel): always confirm.
        upload = "ask";

        # The wrapper excludes bash (`--exclude-tools bash`) in favour of the
        # cli-tools wrappers; this only applies to `pi-bash`
        # (`unrestrictedBinName`).
        bash = "ask";

        # Read-only CLI wrappers from ./extensions/cli-tools.
        jj-status = "allow";
        jj-diff = "allow";
        jj-log = "allow";
        jj-show = "allow";
        jj-bookmark-list = "allow";
        git-status = "allow";
        git-diff = "allow";
        git-log = "allow";
        # Read-only GitHub PR review view (network egress, but read-only).
        gh-pr-comments = "allow";
        rg = "allow";
        cargo-dependency-path = "allow";
        fd = "allow";
        # Read-only JSON querying via jq (cli-tools/jq.ts). jq can't write
        # files or touch the network, so the tool itself is allowed; the
        # `path` / `external_directory` gates still apply to its `path` param.
        jq = "allow";
        # Read-only lynk link navigation (cli-tools/lynk.ts); `lynk-context`
        # runs without TYPESAFE_API_KEY so it stays local.
        lynk-lint = "allow";
        lynk-resolve = "allow";
        lynk-backlinks = "allow";
        lynk-context = "allow";
        lynk-affected = "allow";
        # Read-only view of the user's rumba PR review (cli-tools/rumba.ts).
        rumba-focus = "allow";

        # Pinned to the cwd flake with hardcoded flags (see
        # cli-tools/nix.ts); builds stay inside the Nix sandbox.
        nix-eval = "allow";
        nix-build = "allow";
        nix-flake-info = "allow";
        nix-log = "allow";

        external_directory = {
          "*" = "ask";
          # Reject the store root itself (e.g. `fd /nix/store`) while leaving
          # individual store paths to their own rules. A pattern without `*`
          # matches only that exact (normalized) path; the trailing-slash
          # spelling is denied too so it can't slip through `/nix/store/*`.
          "/nix/store" = {
            action = "deny";
            reason = "Don't search the whole Nix store; use a specific store path";
          };
          "/nix/store/" = "deny";
          # Anything below a store path is fine. This is the bare (both
          # directions) key rather than `external_directory_read` because
          # extension tools (fd, rg, jq, ...) consult read and write
          # most-restrictively; writes would fail anyway since the store is
          # read-only. `?*` requires at least one character after the slash,
          # so the root denies above still win for `/nix/store` and
          # `/nix/store/` (plain `*` would match the latter, and Nix's sorted
          # attr order would put it after the deny).
          "/nix/store/?*" = "allow";
        }
        // lib.listToAttrs (
          lib.concatMap (d: [
            {
              name = builtins.unsafeDiscardStringContext d;
              value = "allow";
            }
            {
              name = builtins.unsafeDiscardStringContext "${d}/*";
              value = "allow";
            }
          ]) (config.programs.pi.referenceDirs ++ [ config.programs.pi.referenceLinkDir ] ++ cargoSourceDirs)
        );
      };
    };
  };
}

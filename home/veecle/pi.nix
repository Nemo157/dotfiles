{ lib, ... }:
{
  programs.pi.mcpServers = {
    sentry.url = "https://mcp.sentry.dev/mcp";
    linear.url = "https://mcp.linear.app/mcp";
  };

  programs.pi.appendSystem = lib.mkAfter ''
    ## Veecle commit messages

    Use conventional commit prefixes and `Refs:` or `Closes:` trailers.
  '';
}

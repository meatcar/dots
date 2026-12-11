{
  config,
  llm-agents,
  ...
}:
{
  home.packages = [
    llm-agents.antigravity-cli
    llm-agents.antigravity-hub
  ];

  # NOTE: Antigravity treats .agents/ as project-local only; global discovery
  # reads ~/.gemini/{,config/}AGENTS.md and ~/.gemini/config/skills/.
  home.file = {
    ".gemini/AGENTS.md".source =
      config.lib.file.mkOutOfStoreSymlink "${config.home.homeDirectory}/.agents/AGENTS.md";
    ".gemini/config/AGENTS.md".source = config.me.llms.agents;
    ".gemini/config/skills".source =
      config.lib.file.mkOutOfStoreSymlink "${config.home.homeDirectory}/.agents/skills";
  };
}

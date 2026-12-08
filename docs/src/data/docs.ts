export const siteConfig = {
  name: "Griphook",
  strapline: "Bitwarden credentials for agents, one Touch ID at a time",
  description:
    "Griphook lets AI agents ask for credentials from your Bitwarden vault. You approve each release with one Touch ID, and the agent gets files that delete themselves.",
  repoUrl: "https://github.com/amxv/griphook"
} as const;

export const docCategories = ["Start", "Agents", "Security"] as const;

export const primaryNav = [
  { href: "/docs", label: "Docs" },
  { href: "/docs/agents", label: "For agents" },
  { href: siteConfig.repoUrl, label: "GitHub", external: true }
];

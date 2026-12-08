import { defineConfig } from "astro/config";
import zueDocs from "zuedocs/astro";

export default defineConfig({
  site: "https://griphook.ashray.xyz",
  output: "static",
  integrations: [zueDocs()]
});

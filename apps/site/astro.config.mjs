import { defineConfig } from "astro/config";

export default defineConfig({
  site: "https://tamok.dev",
  output: "static",
  markdown: {
    shikiConfig: {
      themes: {
        dark: "github-dark-default",
        light: "github-light-default",
      },
      defaultColor: false,
      wrap: false,
    },
  },
});

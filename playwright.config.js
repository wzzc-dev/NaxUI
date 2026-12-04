const { defineConfig, devices } = require("@playwright/test");

const projects = [
  {
    name: "chromium",
    use: {
      ...devices["Desktop Chrome"],
      viewport: { width: 1000, height: 900 },
    },
  },
  {
    name: "firefox",
    use: {
      ...devices["Desktop Firefox"],
      viewport: { width: 1000, height: 900 },
    },
  },
  {
    name: "webkit",
    use: {
      ...devices["Desktop Safari"],
      viewport: { width: 1000, height: 900 },
    },
  },
];

if (process.env.NAXUI_REAL_CHROMIUM) {
  projects.push(
    {
      name: "chrome-real",
      use: {
        ...devices["Desktop Chrome"],
        channel: "chrome",
        viewport: { width: 1000, height: 900 },
      },
    },
    {
      name: "edge-real",
      use: {
        ...devices["Desktop Edge"],
        channel: "msedge",
        viewport: { width: 1000, height: 900 },
      },
    },
  );
}

module.exports = defineConfig({
  testDir: "./tests/web/e2e",
  timeout: 45_000,
  expect: {
    timeout: 10_000,
  },
  fullyParallel: false,
  workers: 1,
  forbidOnly: Boolean(process.env.CI),
  retries: process.env.CI ? 1 : 0,
  reporter: [
    ["list"],
    ["html", { outputFolder: "test-results/html", open: "never" }],
  ],
  use: {
    headless: true,
    actionTimeout: 15_000,
    trace: "retain-on-failure",
    screenshot: "only-on-failure",
  },
  outputDir: "test-results/artifacts",
  projects,
});

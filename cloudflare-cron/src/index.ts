export interface Env {
  GITHUB_TOKEN: string;
  GITHUB_REPO: string;
  WORKFLOW_FILE: string;
}

export default {
  async scheduled(_controller: ScheduledController, env: Env, _ctx: ExecutionContext): Promise<void> {
    const repo = env.GITHUB_REPO || "filip-solecki/jutrznia-carplay";
    const workflow = env.WORKFLOW_FILE || "daily-jutrznia.yml";

    // Compute today's date in Europe/Warsaw
    const today = new Intl.DateTimeFormat("en-CA", {
      timeZone: "Europe/Warsaw",
      year: "numeric",
      month: "2-digit",
      day: "2-digit",
    }).format(new Date());

    // Skip if today's Jutrznia is already published on GitHub Pages
    try {
      const checkResp = await fetch("https://filip-solecki.github.io/jutrznia-carplay/today.json", {
        cf: { cacheTtl: 0 },
      } as RequestInit);
      if (checkResp.ok) {
        const data = (await checkResp.json()) as { date?: string };
        if (data.date === today) {
          console.log(`Jutrznia for ${today} already published. Skipping dispatch.`);
          return;
        }
      }
    } catch (err) {
      console.log("Could not pre-check today.json, proceeding with dispatch:", err);
    }

    const url = `https://api.github.com/repos/${repo}/actions/workflows/${workflow}/dispatches`;
    const resp = await fetch(url, {
      method: "POST",
      headers: {
        Authorization: `Bearer ${env.GITHUB_TOKEN}`,
        Accept: "application/vnd.github+json",
        "User-Agent": "jutrznia-cloudflare-cron",
        "Content-Type": "application/json",
      },
      body: JSON.stringify({
        ref: "main",
        inputs: { date: today },
      }),
    });

    if (!resp.ok) {
      const body = await resp.text();
      throw new Error(`GitHub dispatch failed (${resp.status}): ${body}`);
    }
    console.log(`Dispatched ${workflow} for ${today} successfully.`);
  },
};

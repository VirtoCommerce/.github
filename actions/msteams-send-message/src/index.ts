import * as core from "@actions/core";

async function sendTeamsMessage(webhookUri: string, body: string): Promise<void> {
    // Node's built-in fetch replaces the deprecated `request` package (critical advisories, no fix).
    // As before, a failed delivery does not fail the step: it is reported as a warning.
    try {
        const response = await fetch(webhookUri, {
            method: "POST",
            headers: { "Content-Type": "application/json" },
            body: body
        });
        if (!response.ok) {
            core.warning(`Teams webhook returned ${response.status} ${response.statusText}`);
        }
    } catch (error) {
        core.warning(`Teams webhook request failed: ${(error as Error).message}`);
    }
}

async function run(): Promise<void> {

    const webhookUri = core.getInput("webhook_uri");
    const body = core.getInput("body");

    await sendTeamsMessage(webhookUri, body);

}

run().catch(error => core.setFailed(error.message));

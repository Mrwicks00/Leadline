// Copies the deployment record next to the app so the page shows the addresses that are actually deployed.
// If the source file is not there (for example a host that builds only the app folder), keep the committed copy.
import { copyFileSync, existsSync, mkdirSync } from "node:fs";
const src = new URL("../../deployments/unichain-sepolia.json", import.meta.url);
const dst = new URL("../src/lib/deployments.json", import.meta.url);
mkdirSync(new URL("../src/lib", import.meta.url), { recursive: true });
if (existsSync(src)) {
  copyFileSync(src, dst);
  console.log("synced deployments/unichain-sepolia.json");
} else if (existsSync(dst)) {
  console.log("deployments file not found next to the app, using the committed copy");
} else {
  throw new Error("no deployments.json available");
}

// Copies the deployment record next to the app so the page always shows the addresses that are actually deployed.
import { copyFileSync, mkdirSync } from "node:fs";
mkdirSync(new URL("../src/lib", import.meta.url), { recursive: true });
copyFileSync(new URL("../../deployments/unichain-sepolia.json", import.meta.url), new URL("../src/lib/deployments.json", import.meta.url));
console.log("synced deployments/unichain-sepolia.json");

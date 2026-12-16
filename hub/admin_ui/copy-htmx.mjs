// Copies the pinned htmx build into the Hub's static folder.
import { copyFileSync } from "node:fs";

copyFileSync("node_modules/htmx.org/dist/htmx.min.js", "../app/static/htmx.min.js");
console.log("Copied htmx.min.js");

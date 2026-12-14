// Writes the static update feed that released copies of Jetport read (Squirrel.Mac's JSON-file
// format). It names one release as current; a running copy with an older version downloads it.
//
// Usage: node make-update-feed.mjs <version> <zip-file> <download-url> <output-file>
import { createHash } from 'node:crypto';
import { readFileSync, writeFileSync } from 'node:fs';

const [version, zipFile, url, output] = process.argv.slice(2);
if (!version || !zipFile || !url || !output) {
  console.error('usage: node make-update-feed.mjs <version> <zip-file> <download-url> <output-file>');
  process.exit(2);
}

const zip = readFileSync(zipFile);
const feed = {
  currentRelease: version,
  releases: [{
    version,
    updateTo: {
      version,
      name: version,
      pub_date: new Date().toISOString(),
      url,
      // Checked by the updater before the archive is opened.
      sha256: createHash('sha256').update(zip).digest('hex'),
      size: zip.length,
    },
  }],
};
writeFileSync(output, `${JSON.stringify(feed, null, 2)}\n`);

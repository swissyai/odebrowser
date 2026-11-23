const fs = require('node:fs/promises');
const path = require('node:path');

const textExtensions = new Set(['.css', '.html', '.js', '.json', '.map', '.md', '.txt', '.xml']);

async function filesUnder(directory) {
  const entries = await fs.readdir(directory, {withFileTypes: true});
  const nested = await Promise.all(
    entries.map(async (entry) => {
      const candidate = path.join(directory, entry.name);
      if (entry.isDirectory()) return filesUnder(candidate);
      if (entry.isFile() && textExtensions.has(path.extname(entry.name))) return [candidate];
      return [];
    }),
  );
  return nested.flat();
}

async function main() {
  const outputDirectory = path.resolve(process.argv[2]);
  const siteDirectory = process.cwd();
  const siteDirectoryPatterns = new Set([
    siteDirectory,
    siteDirectory.replaceAll(path.sep, '/'),
    siteDirectory.replaceAll(path.sep, '\\'),
  ]);

  const files = await filesUnder(outputDirectory);
  await Promise.all(
    files.map(async (file) => {
      const original = await fs.readFile(file, 'utf8');
      let sanitized = original;

      for (const siteDirectoryPattern of siteDirectoryPatterns) {
        sanitized = sanitized.replaceAll(siteDirectoryPattern, '@site');
      }

      if (sanitized !== original) await fs.writeFile(file, sanitized);
    }),
  );
}

main().catch((error) => {
  console.error(error);
  process.exitCode = 1;
});

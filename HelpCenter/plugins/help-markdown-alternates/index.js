const fs = require('node:fs/promises');
const path = require('node:path');
const {parseMarkdownFile, DEFAULT_PARSE_FRONT_MATTER} = require('@docusaurus/utils');

async function markdownFiles(directory) {
  const entries = await fs.readdir(directory, {withFileTypes: true});
  const nested = await Promise.all(
    entries.map(async (entry) => {
      const absolute = path.join(directory, entry.name);
      if (entry.isDirectory()) return markdownFiles(absolute);
      if (entry.isFile() && /\.mdx?$/.test(entry.name)) return [absolute];
      return [];
    }),
  );
  return nested.flat().sort();
}

function readJsxAttribute(tagSource, name) {
  const doubleQuoted = tagSource.match(new RegExp(`\\b${name}="([^"]*)"`));
  if (doubleQuoted) return doubleQuoted[1];
  const singleQuoted = tagSource.match(new RegExp(`\\b${name}='([^']*)'`));
  return singleQuoted ? singleQuoted[1] : '';
}

function cleanMarkdownForAgents(rawContent, siteOrigin, baseUrl) {
  const normalizedBase = `${siteOrigin.replace(/\/+$/, '')}${baseUrl}`;
  let text = rawContent
    .replace(/^import\s+.*$/gm, '')
    .replace(/^export\s+.*$/gm, '')
    .replace(/<HelpSearch\s*\/>/g, '')
    .replace(/<GuideScreenshot\b[\s\S]*?\/>/g, (tag) => {
      const src = readJsxAttribute(tag, 'src');
      const alt = readJsxAttribute(tag, 'alt');
      const caption = readJsxAttribute(tag, 'caption');
      const imageUrl = src.startsWith('/')
        ? `${normalizedBase}${src.replace(/^\/+/, '')}`
        : src;
      const lines = [`![${alt}](${imageUrl})`];
      if (caption) lines.push('', `*${caption}*`);
      return lines.join('\n');
    })
    .replace(/<div className="guide-home-grid">\s*([\s\S]*?)<\/div>/g, (_, inner) => {
      const items = [...inner.matchAll(/<a href="([^"]+)"><strong>([\s\S]*?)<\/strong><span>([\s\S]*?)<\/span><\/a>/g)]
        .map((match) => {
          const href = match[1].replace(/^\.\//, '');
          const label = match[2].trim();
          const summary = match[3].trim();
          return `- [${label}](${normalizedBase}${href}): ${summary}`;
        });
      return items.join('\n');
    })
    .replace(/^(#{1,6}\s+.*?)[ \t]*\{#[a-z0-9-]+\}[ \t]*$/gm, '$1')
    .replace(/\n{3,}/g, '\n\n')
    .trim();

  return `${text}\n`;
}

function formatLlmsTxt(docsById, sidebarItems, siteOrigin, baseUrl) {
  const normalizedBase = `${siteOrigin.replace(/\/+$/, '')}${baseUrl}`;
  const lines = [
    '# Ode Help',
    '',
    '> Help articles for Ode for Mac, written around the things people want to do.',
    '',
  ];

  const formatEntry = (doc) => {
    const canonicalUrl = doc.slug ? `${normalizedBase}${doc.slug}/` : normalizedBase;
    const mdUrl = `${normalizedBase}${doc.slug || 'index'}.md`;
    const desc = doc.description ? `: ${doc.description}` : '';
    return `- [${doc.title}](${canonicalUrl}) ([Markdown](${mdUrl}))${desc}`;
  };

  for (const item of sidebarItems) {
    if (typeof item === 'string') {
      const doc = docsById.get(item);
      if (doc) lines.push(formatEntry(doc));
      continue;
    }
    if (item && item.type === 'category' && Array.isArray(item.items)) {
      lines.push('', `## ${item.label}`, '');
      for (const childId of item.items) {
        if (typeof childId !== 'string') continue;
        const doc = docsById.get(childId);
        if (doc) lines.push(formatEntry(doc));
      }
    }
  }

  return `${lines.join('\n').trim()}\n`;
}

function injectMarkdownAlternateLink(html, markdownUrl) {
  const linkTag = `<link rel="alternate" type="text/markdown" href="${markdownUrl}">`;
  if (html.includes('type="text/markdown"')) return html;
  const headCloseIndex = html.indexOf('</head>');
  if (headCloseIndex === -1) return html;
  return `${html.slice(0, headCloseIndex)}${linkTag}${html.slice(headCloseIndex)}`;
}

module.exports = function helpMarkdownAlternates(context) {
  const docsDirectory = path.join(context.siteDir, 'docs');
  const sidebarsPath = path.join(context.siteDir, 'sidebars.js');

  return {
    name: 'help-markdown-alternates',
    async loadContent() {
      const files = await markdownFiles(docsDirectory);
      return Promise.all(
        files.map(async (file) => {
          const fileContent = await fs.readFile(file, 'utf8');
          const {frontMatter, content, contentTitle} = await parseMarkdownFile({
            filePath: file,
            fileContent,
            parseFrontMatter: DEFAULT_PARSE_FRONT_MATTER,
          });
          const id = path.relative(docsDirectory, file).replace(/\\/g, '/').replace(/\.mdx?$/, '');
          const rawSlug = typeof frontMatter.slug === 'string' && frontMatter.slug
            ? frontMatter.slug
            : `/${id.replace(/\/index$/, '')}`;
          const slug = rawSlug.replace(/^\/+|\/+$/g, '');
          return {
            id,
            slug,
            title: frontMatter.title || contentTitle || id.split('/').pop(),
            description: frontMatter.description || '',
            markdown: cleanMarkdownForAgents(
              content,
              context.siteConfig.url,
              context.siteConfig.baseUrl,
            ),
          };
        }),
      );
    },
    async postBuild({content, outDir, siteConfig}) {
      const docs = content || [];
      const docsById = new Map(docs.map((doc) => [doc.id, doc]));
      const sidebars = require(sidebarsPath);
      const sidebarItems = Array.isArray(sidebars.helpSidebar) ? sidebars.helpSidebar : [];
      const normalizedBase = `${siteConfig.url.replace(/\/+$/, '')}${siteConfig.baseUrl}`;

      const llmsTxt = formatLlmsTxt(docsById, sidebarItems, siteConfig.url, siteConfig.baseUrl);
      await fs.writeFile(path.join(outDir, 'llms.txt'), llmsTxt, 'utf8');

      await Promise.all(
        docs.map(async (doc) => {
          const mdFilename = `${doc.slug || 'index'}.md`;
          const mdOutPath = path.join(outDir, mdFilename);
          await fs.mkdir(path.dirname(mdOutPath), {recursive: true});
          await fs.writeFile(mdOutPath, doc.markdown, 'utf8');

          const htmlOutPath = doc.slug
            ? path.join(outDir, doc.slug, 'index.html')
            : path.join(outDir, 'index.html');
          try {
            const html = await fs.readFile(htmlOutPath, 'utf8');
            const updatedHtml = injectMarkdownAlternateLink(html, `${normalizedBase}${mdFilename}`);
            if (updatedHtml !== html) {
              await fs.writeFile(htmlOutPath, updatedHtml, 'utf8');
            }
          } catch (error) {
            if (error.code !== 'ENOENT') throw error;
          }
        }),
      );
    },
  };
};

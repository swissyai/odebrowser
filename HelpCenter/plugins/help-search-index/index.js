const fs = require('node:fs/promises');
const path = require('node:path');
const {parseMarkdownFile, DEFAULT_PARSE_FRONT_MATTER} = require('@docusaurus/utils');

function plainText(markdown) {
  return markdown
    .replace(/\{#[\w-]+\}/g, ' ')
    .replace(/^import .*$/gm, ' ')
    .replace(/^export .*$/gm, ' ')
    .replace(/```[\s\S]*?```/g, ' ')
    .replace(/`([^`]+)`/g, '$1')
    .replace(/!\[[^\]]*\]\([^)]*\)/g, ' ')
    .replace(/\[([^\]]+)\]\([^)]*\)/g, '$1')
    .replace(/<[^>]+>/g, ' ')
    .replace(/[#{>*_~|]/g, ' ')
    .replace(/\s+/g, ' ')
    .trim();
}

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

module.exports = function helpSearchIndex(context) {
  const docsDirectory = path.join(context.siteDir, 'docs');
  return {
    name: 'help-search-index',
    async loadContent() {
      const files = await markdownFiles(docsDirectory);
      return Promise.all(files.map(async (file) => {
        const fileContent = await fs.readFile(file, 'utf8');
        const {frontMatter, content} = await parseMarkdownFile({
          filePath: file,
          fileContent,
          parseFrontMatter: DEFAULT_PARSE_FRONT_MATTER,
        });
        const relative = path.relative(docsDirectory, file).replace(/\\/g, '/').replace(/\.mdx?$/, '');
        const slug = typeof frontMatter.slug === 'string' && frontMatter.slug
          ? frontMatter.slug
          : `/${relative.replace(/\/index$/, '')}`;
        const normalizedSlug = slug === '/' ? '/' : `/${slug.replace(/^\/+|\/+$/g, '')}/`;
        const text = plainText(content);
        return {
          title: frontMatter.title || relative.split('/').pop(),
          description: frontMatter.description || text.slice(0, 180),
          keywords: Array.isArray(frontMatter.keywords) ? frontMatter.keywords : [],
          slug: normalizedSlug,
          text,
        };
      }));
    },
    async contentLoaded({content, actions}) {
      await actions.createData('search-index.json', JSON.stringify(content));
    },
  };
};

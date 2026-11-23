import React, {useDeferredValue, useMemo, useRef, useState} from 'react';
import Link from '@docusaurus/Link';

export default function HelpSearch() {
  const [entries, setEntries] = useState(null);
  const [query, setQuery] = useState('');
  const deferredQuery = useDeferredValue(query);
  const loadingRef = useRef(null);

  function ensureIndexLoaded() {
    if (entries !== null || loadingRef.current) return;
    loadingRef.current = import('@generated/help-search-index/default/search-index.json')
      .then((mod) => {
        setEntries(mod.default ?? mod);
      })
      .catch(() => {
        loadingRef.current = null;
      });
  }

  const normalizedQuery = deferredQuery.trim().toLocaleLowerCase();
  const results = useMemo(() => {
    if (!normalizedQuery || !entries) return [];
    return entries
      .map((entry) => {
        const title = entry.title.toLocaleLowerCase();
        const haystack = [entry.title, entry.description, ...entry.keywords, entry.text]
          .join(' ')
          .toLocaleLowerCase();
        const score = title.includes(normalizedQuery) ? 0 : haystack.includes(normalizedQuery) ? 1 : 2;
        return {...entry, score};
      })
      .filter((entry) => entry.score < 2 && entry.slug !== '/')
      .sort((left, right) => left.score - right.score || left.title.localeCompare(right.title))
      .slice(0, 8);
  }, [entries, normalizedQuery]);

  return (
    <section className="help-search" aria-labelledby="help-search-label">
      <label id="help-search-label" htmlFor="help-search-input">Search</label>
      <div className="help-search-field">
        <span aria-hidden="true">⌕</span>
        <input
          id="help-search-input"
          type="search"
          value={query}
          onFocus={ensureIndexLoaded}
          onChange={(event) => {
            ensureIndexLoaded();
            setQuery(event.target.value);
          }}
          placeholder="Search articles"
          autoComplete="off"
          aria-describedby="help-search-status"
        />
      </div>
      <p id="help-search-status" className="help-search-status" aria-live="polite">
        {normalizedQuery
          ? entries === null
            ? 'Loading articles…'
            : `${results.length} ${results.length === 1 ? 'article' : 'articles'}`
          : ''}
      </p>
      {normalizedQuery && entries !== null && (
        results.length > 0 ? (
          <ul className="help-search-results">
            {results.map((entry) => (
              <li key={entry.slug}>
                <Link to={entry.slug}>
                  <strong>{entry.title}</strong>
                  <span>{entry.description}</span>
                </Link>
              </li>
            ))}
          </ul>
        ) : (
          <p className="help-search-empty">No matching articles.</p>
        )
      )}
    </section>
  );
}

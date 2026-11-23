import React from 'react';
import useBaseUrl from '@docusaurus/useBaseUrl';

export default function GuideScreenshot({src, alt, caption, width, height}) {
  return (
    <figure className="guide-screenshot">
      <img
        src={useBaseUrl(src)}
        alt={alt}
        width={width}
        height={height}
        loading="lazy"
        decoding="async"
      />
      {caption && <figcaption>{caption}</figcaption>}
    </figure>
  );
}

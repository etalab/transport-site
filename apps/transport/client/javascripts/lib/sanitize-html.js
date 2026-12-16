import DOMPurify from 'dompurify'

/**
 * Sanitize HTML strings for safe insertion into the DOM via innerHTML.
 *
 * Only allows <div> and <span class="..."> tags — everything else is stripped.
 * This covers autocomplete.js's highlighting spans while blocking:
 * - <script> tags and event handlers (onclick, onerror, etc.)
 * - javascript: URIs, SVG abuse vectors, CSS expressions
 * - Any other HTML that could execute code
 */
export function sanitizeHtml(html) {
  return DOMPurify.sanitize(html, {
    ALLOWED_TAGS: ['div', 'span'],
    ALLOWED_ATTR: ['class']
  })
}

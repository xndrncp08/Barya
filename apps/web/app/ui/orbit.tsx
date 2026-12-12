/**
 * The approved Orbit geometry, unchanged from public/brand/symbol.svg. Colours come from CSS so the mark
 * follows the appearance: the light and dark brand colourings, or a single colour where it sits on forest.
 * `reveal` sweeps the ribbons in once (launch and sign-in); reduced motion shows it at rest.
 */
export function OrbitMark({ size = 28, reveal = false, className = "", title }: { size?: number; reveal?: boolean; className?: string; title?: string }) {
  return <svg className={`orbit${reveal ? " orbit-reveal" : ""} ${className}`} viewBox="0 0 160 160" width={size} height={size} role={title ? "img" : undefined} aria-label={title} aria-hidden={title ? undefined : true}>
    <g className="ribbon-back"><path className="o-back" d="M108 65C135 58 153 65 153 83C151 111 92 148 49 148C22 148 12 137 20 119C31 98 61 83 84 78C75 88 63 97 54 107C44 120 44 130 60 129C84 128 115 111 126 93C133 82 125 73 108 65Z"/><path className="o-accent" d="M84 78C64 89 46 103 42 117C38 133 50 137 69 134C96 130 124 111 136 94C124 117 93 138 68 143C42 149 24 140 31 123C39 103 64 87 84 78Z"/></g>
    <g className="ribbon-front"><path className="o-front" d="M10 56C31 36 68 15 108 12C137 10 155 22 152 41C149 64 122 86 92 102C71 113 50 119 34 120C44 110 57 102 72 91C99 71 127 49 128 36C129 21 81 27 46 42C30 48 19 54 10 56Z"/><path className="o-accent" d="M10 56C36 40 65 24 103 21C119 20 129 25 128 36C126 27 88 27 46 42C29 49 18 54 10 56Z"/></g>
    <g className="star"><path className="o-star" d="M77 45C78 53 81 57 90 58C81 59 78 63 77 71C76 63 73 59 64 58C73 57 76 53 77 45Z"/></g>
  </svg>;
}

/** The wordmark letterforms from public/brand/wordmark.svg, drawn in the current text colour. */
export function Wordmark({ height = 20 }: { height?: number }) {
  return <svg className="wordmark" viewBox="0 18 305 104" height={height} width={Math.round(height * 305 / 104)} aria-hidden="true">
    <path fill="currentColor" fillRule="evenodd" d="M0 20H15V49C20 44 27 41 35 41C50 41 61 53 61 69C61 86 50 98 35 98C27 98 20 95 15 90V96H0ZM15 69C15 78 21 84 30 84C39 84 46 78 46 69C46 60 39 55 30 55C21 55 15 60 15 69Z M94 41C102 41 109 44 114 49V43H129V96H114V90C109 95 102 98 94 98C79 98 68 86 68 69C68 53 79 41 94 41ZM83 69C83 78 89 84 98 84C107 84 114 78 114 69C114 60 107 55 98 55C89 55 83 60 83 69Z M140 43H155V52C159 45 166 41 178 42V57C166 56 155 60 155 74V96H140Z M182 43H198L211 75L224 43H240L217 98C211 113 204 121 187 121V107C195 107 200 104 204 94Z M270 41C278 41 285 44 290 49V43H305V96H290V90C285 95 278 98 270 98C255 98 244 86 244 69C244 53 255 41 270 41ZM259 69C259 78 265 84 274 84C283 84 290 78 290 69C290 60 283 55 274 55C265 55 259 60 259 69Z"/>
  </svg>;
}

/**
 * An orbit traced behind a hero figure, with one satellite travelling it (about half a minute per lap).
 * Decorative: hidden from assistive technology; Reduce Motion hides the satellite (depth.css).
 */
export function OrbitTrace({ className = "hero-orbit" }: { className?: string }) {
  const lap = "M40 150A330 110 0 1 1 700 150A330 110 0 1 1 40 150";
  return <svg className={className} viewBox="0 0 740 300" aria-hidden="true" focusable="false">
    <g transform="rotate(-10 370 150)">
      <ellipse cx="370" cy="150" rx="330" ry="110" />
      <ellipse cx="370" cy="150" rx="246" ry="76" />
      <circle className="satellite" r="3.4"><animateMotion dur="28s" repeatCount="1" fill="freeze" path={lap} /></circle>
    </g>
  </svg>;
}

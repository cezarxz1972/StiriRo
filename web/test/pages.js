// Small pages with the real markup of each outlet (1 January 2027).
export const protvCard = ({ slug, title, credit = '', date, video = false }) => `<article class="article-card category-card ">
  <a href="https://stirileprotv.ro/stiri/${slug}.html">
    <div class="article-img-wrapper"><picture><source srcset="https://stirileprotv.ro/img/x.webp 360w" />
      <img src="https://stirileprotv.ro/img/2026/12/29/145655/poza.jpg?fm=jpg&amp;w=360" alt="poza" /></picture>
      ${video ? '<svg class="video-icon" width="37"><path d="M1"/></svg>' : ''}${credit ? `<div class="article-source">${credit}</div>` : ''}</div>
    <div class="text-wrapper"><h2>${title}</h2><time datetime="${date}" class="article-date">05-04-2026 | 13:46</time></div>
  </a></article>`;

export const protvPage = (slug, cards, last = 1, heading = '') => `<html><head><link rel="canonical" href="https://stirileprotv.ro/stiri-despre/${slug}/"></head><body><nav class="navbar"></navbar>
  ${heading ? `<h1>${heading}</h1>` : ''}${cards}${last > 1 ? `<a href="https://stirileprotv.ro/stiri-despre/${slug}/?page=${last}">${last}</a>` : ''}</body></html>`;

export const protvAuthorPage = (slug, name, cards) => `<html><head><link rel="canonical" href="https://stirileprotv.ro/autor/${slug}/"></head><body><h1>${name}</h1>${cards}</body></html>`;

export const observatorCard = ({ id, title, date, image }) => `<div class="stire"><figure>
    <img
      src="${image}"
      srcset="${image} 1x" alt=""></figure>
    <a href="https://observatornews.ro/politic/" class="category">Ştiri politice</a>
    <h3> ${title}</h3>
    <a href="https://observatornews.ro/politic/un-titlu-oarecare-${id}.html" title="x" class="full-link">${title}</a>
    <p>Un rezumat destul de lung pentru a fi citit ca rezumat.</p><span class="data-publicare">pe ${date}</span></div>`;

export const observatorPage = (slug, cards) => `<html><head><link rel="canonical" href="https://observatornews.ro/articole-despre/${slug}/" /></head><body><div class="stiri">${cards}</div>
  <div class="ultimele-stiri desktop-design"><div class="stire"><a href="https://observatornews.ro/social/o-stire-de-azi-fara-legatura-675395.html">21:37 O știre de azi fără nicio legătură</a></div></div></body></html>`;

const latest = '<div><a href="https://agerpres.ro/politic-extern/2027/01/01/sefa-guvernului-danez-va-efectua-o-vizita--1626934" class="text-reset btn-link">Șefa guvernului danez va efectua în curând o vizită în Rwanda</a></div>';
export const agerpresPage = `<html><head><link rel="canonical" href="https://agerpres.ro/politic"></head><body>${latest}<div class="zone-category_left_top">
  <div class="card bg-transparent pb-3 ps-3"><div class="row mt-2"><div class="col-md-4 image-container"><a href="https://agerpres.ro/politic/2026/12/31/bolojan-dupa-20-de-ani-de-apartenenta--1626713"><img class="rounded-3" src="https://agerpres.ro/data/202612/20261231130243_923233.jpg" alt=""></a></div>
  <div class="col-md-8 news-description"><a href="https://agerpres.ro/politic" class="badge">Politic</a> 31-12-2026  12:58
  <h3><a href="https://agerpres.ro/politic/2026/12/31/bolojan-dupa-20-de-ani-de-apartenenta--1626713" class="btn-link">Bolojan: După 20 de ani de apartenență la Uniunea Europeană, suntem o țară mai puternică</a></h3><p>Președintele PNL a transmis joi un mesaj despre aderare.</p></div></div></div>
  </div><div class="zone-category_right_top">${latest}</div></body></html>`;

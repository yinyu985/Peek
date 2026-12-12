const demo = document.querySelector('.demo');
const directions = [...demo.querySelectorAll('[data-side]')];
const reduced = matchMedia('(prefers-reduced-motion: reduce)');
let index = 0;

function setDirection(next) {
  directions[index].removeAttribute('aria-current');
  index = next;
  directions[index].setAttribute('aria-current', 'true');
  demo.dataset.edge = directions[index].dataset.side;
}

demo.querySelector('.note').addEventListener('animationiteration', () => {
  setDirection((index + 1) % directions.length);
});

reduced.addEventListener('change', () => {
  if (reduced.matches) setDirection(0);
});

const viewer = document.querySelector('#viewer');
const panels = document.querySelectorAll('.choices details');
for (const panel of panels) {
  panel.querySelector('summary').addEventListener('click', event => {
    event.preventDefault();
    if (panel.open) return;
    for (const item of panels) item.open = item === panel;
    if (panel.getBoundingClientRect().top < 0) panel.scrollIntoView();
  });
  panel.querySelector('a').addEventListener('click', event => {
    if (!viewer.showModal || event.metaKey || event.ctrlKey || event.altKey || event.shiftKey) return;
    event.preventDefault();
    const image = panel.querySelector('img');
    const large = viewer.querySelector('img');
    large.src = image.src;
    large.alt = image.alt;
    viewer.showModal();
  });
}
viewer.addEventListener('click', event => {
  if (event.target === viewer || event.target.closest('button')) viewer.close();
});

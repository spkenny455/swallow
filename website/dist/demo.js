'use strict';
const all = (selector, root=document) => [...root.querySelectorAll(selector)];
const art = {
  github:'<path fill="currentColor" stroke="none" d="M12 .7a11.5 11.5 0 0 0-3.6 22.4c.6.1.8-.3.8-.6v-2.1c-3.2.7-3.9-1.3-3.9-1.3-.5-1.3-1.3-1.7-1.3-1.7-1.1-.7.1-.7.1-.7 1.1.1 1.8 1.2 1.8 1.2 1 1.7 2.7 1.2 3.3.9.1-.7.4-1.2.7-1.5-2.5-.3-5.2-1.3-5.2-5.7 0-1.3.5-2.3 1.2-3.1-.1-.3-.5-1.5.1-3.1 0 0 1-.3 3.2 1.2a11 11 0 0 1 5.8 0c2.2-1.5 3.2-1.2 3.2-1.2.6 1.6.2 2.8.1 3.1.8.8 1.2 1.8 1.2 3.1 0 4.4-2.7 5.4-5.3 5.7.5.4.8 1.1.8 2.1v3.1c0 .3.2.7.8.6A11.5 11.5 0 0 0 12 .7Z"/>',
};
const icon = name => '<svg aria-hidden="true" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.75" stroke-linecap="round" stroke-linejoin="round">'+art[name]+'</svg>';
all('[data-icon]').forEach(i=>i.outerHTML=icon(i.dataset.icon));

const demo = document.querySelector('.tear-demo');
if (demo) {
const steps = all('.steps button', demo);
const openSource = demo.querySelector('.tear-shot button');
function showStep(index) {
  steps.forEach((step,i) => step.setAttribute('aria-pressed', String(i === index)));
  for (const selector of ['.tear-shot img','.hints p']) {
    all(selector,demo).forEach((item,i) => item.hidden = i !== index);
  }
  openSource.hidden = index !== 1;
}
steps.forEach((step,i) => step.addEventListener('click', () => {
  showStep(i);
  step.focus({preventScroll:true});
}));
openSource.addEventListener('click', () => steps[2].click());
demo.addEventListener('keydown', event => {
  if (event.key === 'Escape' && steps[2].getAttribute('aria-pressed') === 'true') steps[1].click();
});
}

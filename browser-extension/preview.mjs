import { limits } from './plan.mjs';

const $ = selector => document.querySelector(selector);
const loading = $('#loading');
const img = $('img');
const copy = $('#copy');
const message = $('#message');
const token = location.hash.slice(1);
history.replaceState(null, '', location.pathname);
const expired = '无法取得截图。预览在刷新或关闭后失效，请返回原网页重新截图。';

function display({ images, warning }) {
  let index = 0, url;
  const stamp = new Date().toISOString().slice(0, 19).replace(/[-:]/g, '').replace('T', '-');
  const multiple = images.length > 1;
  function select(i) {
    index = i;
    const { png, width, height } = images[i];
    if (url) URL.revokeObjectURL(url);
    url = URL.createObjectURL(png);
    img.src = url;
    img.alt = '网页截图 · 第 ' + (i + 1) + ' 张';
    $('#download').href = url;
    const suffix = multiple ? '-' + String(i + 1).padStart(2, '0') : '';
    $('#download').download = 'note-todo-' + stamp + suffix + '.png';
    $('#stage').scrollTo(0, 0);
    $('#prev').disabled = i === 0;
    $('#next').disabled = i === images.length - 1;
    $('#count').textContent = (i + 1) + ' / ' + images.length;
    $('#size').textContent = width + ' × ' + height + ' 像素 · ' + (png.size / 1048576).toFixed(2) + ' MiB';
    copy.disabled = png.size > limits.copyBytes;
    $('#warning').textContent = warning + (copy.disabled ? ' 此段超过 20 MiB，请下载 PNG。' : '');
    if (multiple) message.textContent = '长页已分段。每次仅保存或复制当前一张，请按顺序操作。';
  }
  $('#prev').onclick = () => select(index - 1);
  $('#next').onclick = () => select(index + 1);
  $('#zoom').onclick = () => {
    const original = img.classList.toggle('original');
    $('#zoom').textContent = original ? '适合宽度' : '原始尺寸';
    $('#zoom').setAttribute('aria-pressed', String(original));
  };
  copy.onclick = async () => {
    const selected = index;
    copy.disabled = true;
    try {
      await navigator.clipboard.write([new ClipboardItem({ 'image/png': images[selected].png })]);
      message.textContent = '已复制' + (multiple ? '第 ' + (selected + 1) + ' 张' : '图片') + '，可在 note-todo 中提取文字。';
    } catch {
      message.textContent = '复制失败，请保持预览页在前台并允许写入剪贴板，或下载 PNG。';
    } finally {
      if (selected === index) copy.disabled = false;
    }
  };
  window.addEventListener('pagehide', () => URL.revokeObjectURL(url), { once: true });
  img.onerror = () => { message.textContent = '图片预览失败，请尝试下载 PNG。'; };
  loading.hidden = true;
  $('nav').hidden = $('#tools').hidden = img.hidden = false;
  $('#pager').hidden = !multiple;
  select(0);
}

if (token) {
  const channel = new BroadcastChannel(token);
  const timeout = setTimeout(() => {
    channel.close();
    loading.textContent = expired;
  }, 12000);
  channel.onmessage = event => {
    clearTimeout(timeout);
    channel.close();
    display(event.data);
  };
  channel.postMessage('ready');
} else {
  loading.textContent = expired;
}

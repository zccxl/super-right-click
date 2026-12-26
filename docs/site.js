const requested = new URLSearchParams(location.search).get("lang");
const english = requested === "en" || (requested !== "zh" && !navigator.language.startsWith("zh"));
const panel = document.querySelector(".panel");
const demo = document.querySelector(".demo");
const play = document.querySelector(".play");
const label = document.querySelector(".play-label");

if (english) {
  document.documentElement.lang = "en";
  document.title = "SuperRightClick · Finder shortcuts and context menu for Mac";
  document.querySelector('meta[name="description"]').content =
    "Batch rename, convert images and merge PDFs in Finder. Free and open source for Apple Silicon and Intel Macs.";
  for (const element of document.querySelectorAll("[data-en]")) {
    element.textContent = element.dataset.en;
  }
  const language = document.querySelector(".language");
  language.href = "?lang=zh";
  language.lang = "zh-Hans";
  language.textContent = "中文";
  panel.src = "quick-panel-en.png";
  panel.alt = "Quick Panel with F highlighted for three selected images";
  demo.alt = "Convert three PNGs to JPG, then undo the conversion";
  document.querySelector("#apple").href = "https://support.apple.com/en-us/102445";
}

const playText = english ? "Watch demo" : "播放演示";
const stopText = english ? "Stop" : "停止";
let playing = false;

function stopDemo() {
  playing = false;
  demo.hidden = true;
  demo.removeAttribute("src");
  panel.hidden = false;
  play.classList.remove("playing");
  label.textContent = playText;
}

play.hidden = false;
label.textContent = playText;
play.addEventListener("click", () => {
  if (playing) {
    stopDemo();
    return;
  }
  playing = true;
  play.classList.add("playing");
  label.textContent = stopText;
  demo.src = english ? "demo-en.gif" : "demo.gif";
});
demo.addEventListener("load", () => {
  if (!playing) return;
  demo.hidden = false;
  panel.hidden = true;
});
demo.addEventListener("error", () => {
  stopDemo();
  label.textContent = english ? "Retry demo" : "重新加载演示";
});
document.addEventListener("keydown", event => {
  if (playing && event.key === "Escape") stopDemo();
});

const english = document.documentElement.lang === "en";
const url = new URL(location.href);
const requested = url.searchParams.get("lang");

// Keep links shared before the English site moved to /en/ working.
if (requested === "en" || requested === "zh") {
  url.searchParams.delete("lang");
  if ((requested === "en") !== english) {
    url.pathname = new URL(document.querySelector(".language").href).pathname;
    location.replace(url);
  } else {
    history.replaceState(null, "", url);
  }
}

const panel = document.querySelector(".panel");
const demo = document.querySelector(".demo");
const play = document.querySelector(".play");
const label = document.querySelector(".play-label");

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
  demo.src = demo.dataset.src;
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

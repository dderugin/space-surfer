const repository = "dderugin/space-surfer";
const download = document.querySelector("#download");
const releasePrefix = `https://github.com/${repository}/releases/download/`;

fetch(`https://api.github.com/repos/${repository}/releases/latest`)
  .then((response) => {
    if (!response.ok) return null;
    return response.json();
  })
  .then((release) => {
    const asset = release?.assets?.find(({ name, browser_download_url: url }) =>
      /^Space-Surfer-v[\d.]+-macOS\.dmg$/.test(name) && url.startsWith(releasePrefix)
    );
    if (asset) download.href = asset.browser_download_url;
  })
  .catch(() => {
    // Keep the published download in the HTML when the API is unavailable.
  });

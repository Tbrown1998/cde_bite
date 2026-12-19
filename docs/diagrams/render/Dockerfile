# Diagram renderer: Mermaid in headless Chromium (Playwright), so diagrams render the
# same on any machine with Docker and nothing else installed.
# Built and run by docs/diagrams/render/render-diagrams.sh. Never deployed.
FROM mcr.microsoft.com/playwright:v1.66.0-noble@sha256:34fd38488e4367bb217f88795119f8f07eb2822ee8684d7f24d3430945319bbe

ENV PLAYWRIGHT_BROWSERS_PATH=/ms-playwright \
    PLAYWRIGHT_SKIP_BROWSER_DOWNLOAD=1 \
    NODE_ENV=production

WORKDIR /opt/render
COPY package.json package-lock.json ./
RUN npm ci --omit=dev --ignore-scripts && npm cache clean --force
COPY render.mjs theme.json ./

USER pwuser
HEALTHCHECK NONE
ENTRYPOINT ["node", "/opt/render/render.mjs"]

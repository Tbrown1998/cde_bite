# Diagrams

Every picture in this repo is drawn from a text file. Most are
[Mermaid](https://mermaid.js.org/), laid out automatically. The two overview pictures
(`hero` and `big_picture`) are SVG files where I place every box myself, because Mermaid's
layout can't fit that much detail into one 16:9 page. One script turns each file into three
pictures.

```text
docs/diagrams/
  src/<name>.mmd     a Mermaid source: what I edit
  src/<name>.svg     a hand-placed source (the two overviews)
  png/<name>.png     still picture at 2x (slides, posts, sharing)
  svg/<name>.svg     vector picture; animated diagrams keep their moving arrows
  gif/<name>.gif     the moving arrows as a looping GIF (animated diagrams only)
  manifest.json      a fingerprint of each source the pictures were drawn from
  render/            the renderer: Dockerfile, render.mjs, theme.json, package lock
```

## How to read my diagrams

Every diagram uses the same colours and arrows, so a box means the same thing on every page.

| What I see | What it means |
|---|---|
| Blue arrow, dashes moving | Data moves this way (rows, files, tables) |
| Grey arrow, dashes moving slowly | A command, a dependency, or a release: one thing tells or waits for another |
| Green arrow | An alert or a message to me (Slack, email) |
| Purple arrow | A sign-in or a secret being read |
| Red arrow ending in a cross | Blocked on purpose: this connection is refused |
| Orange box | Something in my AWS account |
| Light blue box | Something in Snowflake |
| Purple box | GitHub: code, checks, CI roles |
| Grey box | Outside my control (the sources), or a plain step |
| Yellow box | A file, a setting, or a note |
| Green box | A healthy result, or where alerts land |
| Red box | Something has gone wrong |
| Cylinder | Somewhere data is stored (a bucket, a table, a disk) |
| Diamond | A decision: the run goes one way or the other |
| Dashed outline | A boundary: the private network, a subnet, the server |

Numbers on arrows give the order things happen in.

## Every diagram

| Diagram | Shows | Used in |
|---|---|---|
| [hero](gif/hero.gif) | Dev on my laptop, CI in GitHub Actions, production in AWS and Snowflake | Root README (top) |
| [big_picture](gif/big_picture.gif) | Production on one page: every AWS piece, Snowflake, Slack | Root README, deck |
| [daily_run](gif/daily_run.gif) | One nightly run, step by step | Root README |
| [where_it_runs](png/where_it_runs.png) | The same image on my laptop, the server, any machine | Root README, run-the-published-image |
| [troubleshooting_map](png/troubleshooting_map.png) | From a symptom to the layer to check | Root README, troubleshooting |
| [source_registry](gif/source_registry.gif) | `sources.yml` and everything that reads it | pipeline/ |
| [extraction](gif/extraction.gif) | How dlt reads each source and writes landing | pipeline/extract/ |
| [landing_layout](png/landing_layout.png) | Folders and files inside the landing bucket | pipeline/extract/, infra/modules/storage |
| [bronze_load](gif/bronze_load.gif) | Landing file to bronze row, with the file record | pipeline/load/ |
| [dbt_layers](gif/dbt_layers.gif) | Bronze to silver to gold, tests at every hop | dbt/ |
| [gold_star_schema](png/gold_star_schema.png) | The gold tables and their keys | dbt/, data-model |
| [data_quality](gif/data_quality.gif) | Where bad data is caught and what happens to it | dbt/, operations |
| [daily_dag](gif/daily_dag.gif) | The Airflow DAG, grouped | airflow/ |
| [retries_and_alerts](gif/retries_and_alerts.gif) | What happens when a task fails | airflow/, operations |
| [task_runner](gif/task_runner.gif) | How one Airflow task runs a pipeline command | pipeline/orchestration/ |
| [image_layout](png/image_layout.png) | Inside the Docker image, and the Compose services | docker/ |
| [terraform_stacks](png/terraform_stacks.png) | Every Terraform stack and the order they apply in | infra/ |
| [private_network](gif/private_network.gif) | VPC, subnets, NAT, fixed IP, no way in | networking, infra/modules/network |
| [allowlists](gif/allowlists.gif) | Snowflake accepts my pipeline only from my fixed IP | networking, infra/snowflake |
| [reaching_the_host](gif/reaching_the_host.gif) | How I reach the server with no open port | networking, infra/modules/host |
| [storage_and_keys](png/storage_and_keys.png) | Buckets, disk, registry, secrets, one key | infra/modules/storage |
| [aws_roles](png/aws_roles.png) | Every AWS role and who may use it | security, infra/modules/iam |
| [sign_in_map](gif/sign_in_map.gif) | Every sign-in, none with a stored key | security |
| [snowflake_layout](png/snowflake_layout.png) | Databases, roles, users, warehouse | infra/snowflake |
| [host_lifecycle](gif/host_lifecycle.gif) | Boot, run, stop, replace; the disk survives | infra/modules/host |
| [commit_to_production](gif/commit_to_production.gif) | A change from commit to AWS | ci-cd, .github/ |
| [image_release](gif/image_release.gif) | A merged change to the image in production | ci-cd, docker/ |
| [cost_guardrails](png/cost_guardrails.png) | What costs money and what caps it | infra/modules/account |
| [scaling_to_production](png/scaling_to_production.png) | Today versus at scale | scaling-to-production |

## Changing a diagram

1. Edit `src/<name>.mmd`. [Mermaid Live](https://mermaid.live/) previews it in the browser
   (without the logos, which only the renderer loads). For `hero` and `big_picture`, edit
   `src/<name>.svg`: every box, text and arrow has fixed coordinates on one page (the size is in `viewBox`), and
   `<icon name="logos:aws-s3" x="10" y="20" size="48"/>` places a logo.
2. Redraw it:

   ```bash
   bash docs/diagrams/render/render-diagrams.sh            # only sources that changed
   bash docs/diagrams/render/render-diagrams.sh --all      # everything (after a theme change)
   bash docs/diagrams/render/render-diagrams.sh daily_run  # just one
   ```

3. Commit the source and its pictures together. Pre-commit (and CI) run
   `docs/diagrams/render/check_diagrams.py`, which fails if a source changed but its pictures didn't.

A new diagram is a new `.mmd` (or `.svg`) file; the renderer picks it up by itself.

### How the renderer works

`docs/diagrams/render/render-diagrams.sh` builds a small image (Playwright's Chromium with Mermaid) and
runs `render/render.mjs` in it, so the only thing my machine needs is Docker:

1. Load Mermaid and two logo packs ([Iconify](https://icon-sets.iconify.design/) `logos` and
   `mdi`) into a headless browser, with the shared look from `render/theme.json`.
2. Draw each changed Mermaid source to SVG (an SVG source only gets its `<icon>` tags swapped
   for the logos), then screenshot it as a PNG at twice the size.
3. For a diagram with moving arrows (any `animation:` in its source): freeze the animation,
   step it 16 times, 50 ms apart, screenshot each step and join them into a GIF that loops
   without a jump. Frames after the first keep only the pixels that changed, so the GIF stays
   small.
4. Write each source's SHA-256 to `manifest.json`, plus one for the renderer itself, so a
   theme change redraws everything.

### The arrow styles

Each animated diagram defines its arrow styles at the bottom, the same four lines every time:

```text
classDef data stroke:#2563eb,stroke-width:2.5px,stroke-dasharray:10\,6,animation:cdeflow 4s linear infinite
classDef control stroke:#64748b,stroke-width:1.75px,stroke-dasharray:10\,6,animation:cdeflow 8s linear infinite
classDef alert stroke:#16a34a,stroke-width:2px,stroke-dasharray:10\,6,animation:cdeflow 8s linear infinite
classDef access stroke:#9333ea,stroke-width:2px,stroke-dasharray:10\,6,animation:cdeflow 8s linear infinite
```

An arrow gets an ID (`A e1@--> B`) and a style (`class e1 data`). `cdeflow` lives in
`render/theme.json`: it slides the dashes one full pattern (16 px) per loop, which is what
makes the GIF loop with no visible jump.

Logos: `NAME@{ icon: "logos:aws-s3", label: "Landing bucket", pos: "b", h: 44 }`. Mermaid's
ELK layout can't draw icons, so every diagram uses the default layout (dagre).

## Docs

- Mermaid flowcharts, edge IDs and animation: https://mermaid.js.org/syntax/flowchart.html
- Mermaid entity relationship diagrams: https://mermaid.js.org/syntax/entityRelationshipDiagram.html
- Icon packs in Mermaid: https://mermaid.js.org/config/icons.html
- Playwright Docker image: https://playwright.dev/docs/docker

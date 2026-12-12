# demo: a topic whose heading never wraps, however long it is

Prose with **bold**, `code`, a <placeholder> and ROOT/<repo>/<name> that is long
enough to wrap at forty columns and keep going.
A second source line of the same paragraph, with **bold `code` inside** it.

## Lists

- first with `x`
  continued here on a second source line that is long enough to wrap under the hang
  - nested item
    - deeper item with **bold `code` inside** and enough words to wrap under its hang
- second item
1. one
2. two with `y`
3. ten

A paragraph after the lists.

### Tables

| Name | Does |
|---|---|
| `a` | short |
| `bb` | A longer description that has to wrap inside its cell |
| x\|y | `p\|q` and **bold** |

| Flag | Kind | Default | What it does |
|:--|:-:|--:|---|
| `--remote` | switch | off | Runs the command on a remote runner instead of this machine, whatever the default is. |
| `-C DIR` | value | none | Runs as if dev started in DIR. |

## Code

```
dev board add "a fenced line that is never wrapped, however long it is"
```

```luau
local x = 1

return x
```

```
```

The last paragraph.

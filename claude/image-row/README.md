# image-row

A Claude Code plugin. It shows the images you paste as a row on the left, above the prompt.
Each picture has its `Image #N` label, so you can see which is which before you send. The row
gets smaller and wraps when there are many, and goes away when the prompt is empty.

It needs Claude Code in Ghostty or kitty. Claude's own preview on the right still shows while
the cursor touches an `[Image #N]` tag.

## Install

```
/plugin install image-row --marketplace mortennordbye/dotfiles
```

Answer `y` to add the marketplace, then choose the user scope.

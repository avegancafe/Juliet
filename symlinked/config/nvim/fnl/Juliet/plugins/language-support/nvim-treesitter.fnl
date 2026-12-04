(import-macros {: pack} :Juliet.macros)

(pack :nvim-treesitter/nvim-treesitter
      {:branch "main"
       :build ":TSUpdate"
       :lazy false
       :config (fn []
                 (local ts (require :nvim-treesitter))
                 (ts.setup {:install_dir (.. (vim.fn.stdpath :data) :/site)})
                 (ts.install [:bash
                              :cmake
                              :comment
                              :css
                              :dockerfile
                              :fennel
                              :fish
                              :gitignore
                              :go
                              :gomod
                              :graphql
                              :html
                              :http
                              :javascript
                              :jinja
                              :jsdoc
                              :json5
                              :json
                              :latex
                              :lua
                              :make
                              :markdown
                              :markdown_inline
                              :proto
                              :python
                              :regex
                              :ruby
                              :rust
                              :scss
                              :sql
                              :svelte
                              :swift
                              :todotxt
                              :toml
                              :typescript
                              :tsx
                              :vim
                              :vimdoc
                              :vue
                              :yaml
                              :zig])
                 (vim.api.nvim_create_autocmd :FileType
                                              {:group (vim.api.nvim_create_augroup :TS_START
                                                                                   {})
                                               ;; Return nil: a truthy return value
                                               ;; (pcall's `true`) deletes the autocmd.
                                               :callback (fn [args]
                                                           (pcall vim.treesitter.start
                                                                  args.buf)
                                                           nil)})
                 (vim.api.nvim_create_autocmd [:BufEnter
                                               :BufAdd
                                               :BufNew
                                               :BufNewFile
                                               :BufWinEnter]
                                              {:group (vim.api.nvim_create_augroup :TS_FOLD_WORKAROUND
                                                                                   {})
                                               :callback (fn []
                                                           (tset vim.opt
                                                                 :foldmethod
                                                                 :expr)
                                                           (tset vim.opt
                                                                 :foldexpr
                                                                 "v:lua.vim.treesitter.foldexpr()"))}))})

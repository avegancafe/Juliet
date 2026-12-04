(import-macros {: pack} :Juliet.macros)

;; catgoose fork: maintained successor to norcalli/nvim-colorizer.lua
(pack :catgoose/nvim-colorizer.lua
      {:event :VeryLazy :opts {:filetypes ["*"]}})

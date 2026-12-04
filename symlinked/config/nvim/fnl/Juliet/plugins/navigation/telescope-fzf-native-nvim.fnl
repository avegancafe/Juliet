(import-macros {: pack} :Juliet.macros)

;; Loaded as a telescope dependency; telescope's config calls load_extension.
(pack :nvim-telescope/telescope-fzf-native.nvim
      {:lazy true
       :build "cmake -S. -Bbuild -DCMAKE_BUILD_TYPE=Release && cmake --build build --config Release --target install"})

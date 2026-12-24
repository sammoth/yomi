import Foundation

/// Vimscript that Yomi's Neovims load as they start.
enum NeovimSetup {
    /// Writes it for a Neovim that's about to start, and says where it is, for
    /// `source`. Each time: macOS clears old files from the temporary folder
    /// while Yomi is open.
    static func write() -> String {
        do { try script.write(toFile: file, atomically: true, encoding: .utf8) } catch { NSLog("Yomi: writing \(file) failed: \(error)") }
        return file
    }
    private static let file = (NSTemporaryDirectory() as NSString).appendingPathComponent("yomi-nvim-\(getpid()).vim")

    /// Yomi is quitting.
    static func remove() { try? FileManager.default.removeItem(atPath: file) }

    private static let script = #"""
    " What Yomi needs of its Neovims. Loaded before the user's configuration.

    " A file changed on disk. Neovim would stop at a question, perhaps with nobody
    " looking. Buffers with changes are only marked, and `YomiSave` leaves them.
    function! s:Changed(buffer) abort
      let v:fcs_choice = v:fcs_reason ==# 'changed' ? 'reload' : ''
      if v:fcs_reason ==# 'conflict'
        call setbufvar(a:buffer, 'yomi_conflict', 1)
        echohl WarningMsg | echomsg fnamemodify(bufname(a:buffer), ':t') . ' was also changed on disk' | echohl None
      endif
    endfunction

    augroup Yomi
      autocmd!
      autocmd FileChangedShell * call s:Changed(str2nr(expand('<abuf>')))
      autocmd BufReadPost,BufWritePost * unlet! b:yomi_conflict
    augroup END

    " Runs a command in a buffer, also one no window shows.
    function! s:In(buffer, command) abort
      call luaeval('vim.api.nvim_buf_call(_A[1], function() vim.cmd(_A[2]) end)', [a:buffer, a:command])
    endfunction

    function! s:Path(buffer) abort
      return fnamemodify(bufname(a:buffer), ':p')
    endfunction

    " Saves what it can without asking anything. The rest as JSON: path, and
    " whether it was changed on disk too.
    function! YomiSave() abort
      silent! checktime
      let l:left = []
      for l:info in getbufinfo({'bufmodified': 1})
        let l:b = l:info.bufnr
        if empty(l:info.name) || !empty(getbufvar(l:b, '&buftype')) | continue | endif
        if !getbufvar(l:b, 'yomi_conflict', 0)
          try
            call s:In(l:b, 'silent write')
          catch
          endtry
        endif
        if getbufvar(l:b, '&modified')
          call add(l:left, {'path': s:Path(l:b), 'changed': getbufvar(l:b, 'yomi_conflict', 0) ? v:true : v:false})
        endif
      endfor
      return json_encode(l:left)
    endfunction

    " The first line with something on it of each buffer that has no name, so that
    " nothing can save it.
    function! YomiUnnamed() abort
      let l:lines = []
      for l:info in getbufinfo({'bufmodified': 1})
        if !empty(l:info.name) || !empty(getbufvar(l:info.bufnr, '&buftype')) | continue | endif
        let l:line = matchstr(getbufline(l:info.bufnr, 1, '$'), '\S')
        if !empty(l:line) | call add(l:lines, l:line) | endif
      endfor
      return l:lines
    endfunction

    " Quitting: both.
    function! YomiLast() abort
      let l:files = YomiSave()
      return '{"files": ' . l:files . ', "unnamed": ' . json_encode(YomiUnnamed()) . '}'
    endfunction

    " The user chose: this version of a file, or the one on disk.
    function! YomiChoose(path, keep) abort
      for l:b in filter(range(1, bufnr('$')), {_, n -> bufloaded(n) && s:Path(n) ==# a:path})
        call s:In(l:b, a:keep ? 'silent write!' : 'silent edit!')
      endfor
      return YomiSave()
    endfunction

    " Files, or folders they're in, were moved (`new`) or are gone (`''`). `old`
    " are the ways to write the same path.
    function! YomiMoved(old, new) abort
      for l:b in filter(range(1, bufnr('$')), {_, n -> bufexists(n) && !empty(bufname(n)) && empty(getbufvar(n, '&buftype'))})
        let l:path = s:Path(l:b)
        for l:old in a:old
          if l:path !=# l:old && stridx(l:path, l:old . '/') != 0 | continue | endif
          if empty(a:new) || !bufloaded(l:b)
            execute 'silent! bwipeout! ' . l:b
          else
            call nvim_buf_set_name(l:b, a:new . l:path[len(l:old):])
            " Read again, or it wouldn't be written over the file that's there.
            call s:In(l:b, 'silent! edit')
            " Vim keeps the old name in a buffer of its own.
            for l:other in filter(range(1, bufnr('$')), {_, n -> bufexists(n) && n != l:b && s:Path(n) ==# l:path})
              execute 'silent! bwipeout! ' . l:other
            endfor
          endif
          break
        endfor
      endfor
      return ''
    endfunction
    """#
}

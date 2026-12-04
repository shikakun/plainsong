---
"macos": patch
---

行数が多いテキストを表示している場合の挙動を修正し、軽量に動作するように調整しました。  
また、最後の行も最初の行と同じ位置までスクロールできるようにしたので、文末のテキストも書きやすくなりました。  
あわせて、ファイルを開いたときに、まれにスクロールできなくなる不具合を修正しました。

This update improves how Plainsong handles long documents, making it more reliable and responsive.  
You can now scroll the last line up to where the first line sits, so it's easier to keep writing at the end of a document.  
This update also fixes an issue where a document occasionally couldn't be scrolled after it was opened.

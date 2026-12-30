import { memo } from "react";
import { Prism as SyntaxHighlighter } from "react-syntax-highlighter";
import { oneDark } from "react-syntax-highlighter/dist/esm/styles/prism";

import { CopyButton } from "./copy-button";
import styles from "./code-block.module.css";

/**
 * A fenced code block with its language and a copy button. Memoized on the source, so blocks a streaming reply has
 * already finished are not highlighted again for every new chunk.
 */
export const CodeBlock = memo(function CodeBlock({ code, language }: { code: string; language: string }) {
  return (
    <div className={styles.block}>
      <div className={styles.header}>
        <span className={styles.language}>{language}</span>
        <CopyButton value={code} label="Copy code" className={styles.copy} />
      </div>
      <SyntaxHighlighter
        style={oneDark}
        language={language}
        PreTag="div"
        customStyle={{ margin: 0, borderRadius: 0, fontSize: "0.8125rem", maxWidth: "100%", overflowX: "auto" }}
        wrapLongLines
      >
        {code}
      </SyntaxHighlighter>
    </div>
  );
});

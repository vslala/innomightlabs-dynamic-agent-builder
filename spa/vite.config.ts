/// <reference types="vitest/config" />
import { defineConfig } from 'vite'
import react from '@vitejs/plugin-react'
import tailwindcss from '@tailwindcss/vite'
import { publicPagesPlugin } from './scripts/vite-plugin-public-pages'
import { mermaidRuntimePlugin } from './scripts/vite-plugin-mermaid-runtime'
import { nativeHtmlPlugin } from './scripts/vite-plugin-native-html'

export default defineConfig(({ mode, isSsrBuild }) => {
  // The store apps' build (`yarn build:native`): no crawler files, no analytics, its own output folder.
  const native = mode === 'native'
  if (native) {
    // A VITE_API_BASE_URL exported for web development must not leak into a store build: the app's API comes
    // from .env.native unless NATIVE_API_BASE_URL says otherwise (a simulator against a local API).
    delete process.env.VITE_API_BASE_URL
    if (process.env.NATIVE_API_BASE_URL) process.env.VITE_API_BASE_URL = process.env.NATIVE_API_BASE_URL
  }
  return {
    // scripts/prerender.mjs builds the app a second time, for Node: the site's files come from the first build only.
    plugins: [
      react(),
      tailwindcss(),
      ...(isSsrBuild ? [] : [native ? nativeHtmlPlugin() : publicPagesPlugin(), mermaidRuntimePlugin()]),
    ],
    // The footer's year in the prerendered pages; the browser shows its own.
    define: { __BUILD_YEAR__: new Date().getFullYear() },
    // With custom domain (innomightlabs.com), base is '/'
    base: '/',
    // The manifest tells the prerender step which stylesheets each page needs.
    build: { outDir: native ? 'dist-native' : 'dist', manifest: !native, copyPublicDir: !isSsrBuild },
    // Its ES modules import each other without file extensions, which Node refuses: bundle it for prerendering.
    ssr: { noExternal: ['react-syntax-highlighter'] },
    // Tests run against the web adapter unless they install a fake (src/platform/testing.ts).
    test: { setupFiles: ['./src/platform/testSetup.ts'] },
  }
})

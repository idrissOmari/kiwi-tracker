import * as ng from '@angular/compiler-cli';
import path from 'node:path';
import * as ts from 'typescript';
import type { Plugin } from 'vite';
import { defineConfig } from 'vitest/config';

function angularCompilerPlugin(): Plugin {
  const emittedFiles = new Map<string, string>();
  let compiledOnce = false;

  function ensureCompiled(): void {
    if (compiledOnce) return;
    compiledOnce = true;
    const configPath = path.resolve(process.cwd(), 'tsconfig.spec.json');
    const parsed = ng.readConfiguration(configPath, {
      noEmit: false,
      declaration: false,
      sourceMap: false,
      inlineSourceMap: false,
      outDir: path.resolve(process.cwd(), '.vitest-ng-out'),
      rootDir: process.cwd(),
      module: ts.ModuleKind.ES2022,
      target: ts.ScriptTarget.ES2022,
    });
    const host = ts.createCompilerHost(parsed.options, true);
    const ngProgram = ng.createProgram({
      rootNames: parsed.rootNames,
      options: parsed.options,
      host,
    });
    ngProgram.emit({
      emitCallback: ({ program, targetSourceFile, customTransformers }) =>
        program.emit(
          targetSourceFile,
          (fileName, text) => {
            if (fileName.endsWith('.js')) {
              emittedFiles.set(path.resolve(fileName), text);
            }
          },
          undefined,
          false,
          customTransformers
        ),
    });
  }

  return {
    name: 'angular-ivy-vitest-compiler',
    enforce: 'pre',
    transform(_code, id) {
      const cleanId = id.split('?')[0];
      if (!cleanId.endsWith('.ts') || cleanId.includes('node_modules')) {
        return null;
      }
      ensureCompiled();
      const rel = path.relative(process.cwd(), path.resolve(cleanId));
      const outJs = path.resolve(process.cwd(), '.vitest-ng-out', rel.replace(/\.ts$/, '.js'));
      const compiled = emittedFiles.get(outJs);
      return compiled ? { code: compiled, map: null } : null;
    },
  };
}

export default defineConfig({
  plugins: [angularCompilerPlugin()],
  test: {
    globals: true,
    environment: 'jsdom',
    setupFiles: ['src/test-setup.ts'],
    include: ['src/**/*.spec.ts'],
  },
});

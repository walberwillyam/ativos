import React from 'react';
import { X, Download } from 'lucide-react';

interface PresentationModalProps {
  htmlContent: string | null;
  onClose: () => void;
}

/**
 * Abre um relatório HTML em nova aba via Blob URL; se o navegador/PWA bloquear pop-ups,
 * retorna false para que o chamador exiba o relatório no modal embutido em tela cheia.
 */
export function tryOpenHtmlReportWindow(htmlContent: string): boolean {
  const blob = new Blob([htmlContent], { type: 'text/html;charset=utf-8' });
  const blobUrl = URL.createObjectURL(blob);
  const reportWindow = window.open(blobUrl, '_blank');

  if (reportWindow) {
    setTimeout(() => URL.revokeObjectURL(blobUrl), 60000);
    return true;
  }

  URL.revokeObjectURL(blobUrl);
  return false;
}

export default function PresentationModal({ htmlContent, onClose }: PresentationModalProps) {
  if (!htmlContent) return null;

  const handleDownloadHtml = () => {
    const blob = new Blob([htmlContent], { type: 'text/html;charset=utf-8' });
    const url = URL.createObjectURL(blob);
    const a = document.createElement('a');
    a.href = url;
    a.download = `apresentacao-ativos-${new Date().toISOString().split('T')[0]}.html`;
    document.body.appendChild(a);
    a.click();
    document.body.removeChild(a);
    setTimeout(() => URL.revokeObjectURL(url), 5000);
  };

  return (
    <div className="fixed inset-0 z-[9999] bg-slate-950 flex flex-col">
      <div className="h-12 px-4 bg-slate-900 border-b border-slate-800 flex items-center justify-between shrink-0">
        <span className="text-xs font-bold text-slate-300">
          Apresentação Executiva — Visualização Integrada
        </span>
        <div className="flex items-center gap-2">
          <button
            type="button"
            onClick={handleDownloadHtml}
            className="inline-flex items-center gap-1.5 px-3 py-1.5 rounded-lg text-xs font-bold bg-indigo-600 hover:bg-indigo-700 text-white transition cursor-pointer"
          >
            <Download size={14} />
            <span>Baixar HTML</span>
          </button>
          <button
            type="button"
            onClick={onClose}
            className="inline-flex items-center gap-1.5 px-3 py-1.5 rounded-lg text-xs font-bold bg-slate-800 hover:bg-rose-600 text-slate-200 hover:text-white transition cursor-pointer"
          >
            <X size={14} />
            <span>Fechar</span>
          </button>
        </div>
      </div>
      <iframe
        title="Apresentação Diretoria"
        srcDoc={htmlContent}
        className="w-full flex-1 border-0 bg-slate-950"
      />
    </div>
  );
}

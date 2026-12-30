const DOCUMENT_FORMAT_ICONS: Record<string, Resource> = {
  'Excel': $r('app.media.ic_document_excel'),
  'Word': $r('app.media.ic_document_word'),
  'PDF': $r('app.media.ic_document_pdf'),
  'Video': $r('app.media.ic_document_video'),
  'MP4': $r('app.media.ic_document_video'),
  'MOV': $r('app.media.ic_document_video'),
  'M4V': $r('app.media.ic_document_video'),
  'WEBM': $r('app.media.ic_document_video'),
  'MKV': $r('app.media.ic_document_video'),
  '3GP': $r('app.media.ic_document_video'),
  'AVI': $r('app.media.ic_document_video')
};

@Component
export struct DocumentFormatIcon {
  @Prop format: string = '';

  build() {
    if (DOCUMENT_FORMAT_ICONS[this.format]) {
      Image(DOCUMENT_FORMAT_ICONS[this.format])
        .width(34)
        .height(40)
        .objectFit(ImageFit.Contain)
        .accessibilityLevel('no')
    }
  }
}

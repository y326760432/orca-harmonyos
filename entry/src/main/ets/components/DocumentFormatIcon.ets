const DOCUMENT_FORMAT_ICONS: Record<string, Resource> = {
  'Excel': $r('app.media.ic_document_excel'),
  'Word': $r('app.media.ic_document_word'),
  'PDF': $r('app.media.ic_document_pdf')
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

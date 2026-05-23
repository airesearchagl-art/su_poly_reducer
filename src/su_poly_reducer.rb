require 'sketchup.rb'
require 'extensions.rb'

module SuPolyReducer
  unless file_loaded?(__FILE__)
    ex = SketchupExtension.new('SU Poly Reducer', 'su_poly_reducer/main')
    ex.description = 'ポリゴン削減プラグイン (MVP)'
    ex.version     = '0.1.0'
    ex.creator     = 'dev'
    Sketchup.register_extension(ex, true)
    file_loaded(__FILE__)
  end
end
